#define _GNU_SOURCE 1
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "quickjs.h"
#include "artifact.h"
#include "loop.h"
#include "pool.h"
#include "sha256.h"
#include "prelude.h"
#include "runtime_modules.h"
AJO_DEFINE_RUNTIME_EXPORTS
typedef struct { const char *name; AjoRuntimeModuleInit *init; const char *const *exports; } RuntimeModule;
#define AJO_RUNTIME_ENTRY(name, init, exports) { name, init, exports },
static const RuntimeModule runtime_modules[] = {
	AJO_RUNTIME_MODULES(AJO_RUNTIME_ENTRY)
};
#undef AJO_RUNTIME_ENTRY
#define AJO_MANIFEST_LIMIT (1024 * 1024)
#define AJO_ARTIFACT_STRING_LIMIT 4096
#define AJO_ARTIFACT_CHUNK_LIMIT 65535
#define AJO_ARTIFACT_CAPABILITY_LIMIT 256
typedef struct { char *name, *file; char hash[65]; } AjoArtifactChunk;
typedef struct {
	char *dir;
	char *entry;
	AjoArtifactChunk *chunks;
	size_t chunk_count;
	char **capabilities;
	size_t capability_count;
} AjoArtifact;
static int add_runtime_exports(JSContext *ctx, JSModuleDef *module,
	const char *const *exports)
{
	for (; *exports; exports++) {
		if (JS_AddModuleExport(ctx, module, *exports) < 0) { return -1; }
	}
	return 0;
}
static void dump_exception(JSContext *ctx)
{
	JSValue exception = JS_GetException(ctx), stack = JS_UNDEFINED;
	const char *text = JS_ToCString(ctx, exception), *trace = NULL;
	fprintf(stderr, "[ajo] [error] %s\n", text ? text : "JavaScript exception");
	if (JS_IsObject(exception)) {
		stack = JS_GetPropertyStr(ctx, exception, "stack");
		if (!JS_IsException(stack) && !JS_IsUndefined(stack)) trace = JS_ToCString(ctx, stack);
		if (trace) fprintf(stderr, "%s\n", trace);
	}
	JS_FreeCString(ctx, trace); JS_FreeCString(ctx, text);
	JS_FreeValue(ctx, stack); JS_FreeValue(ctx, exception);
}
static int ajo_run_prelude(JSRuntime *runtime, JSContext *ctx)
{
	JSContext *job_ctx;
	JSValue value;
	int jobs;
	value = JS_ReadObject(ctx, ajo_prelude_bytecode,
		ajo_prelude_bytecode_len, JS_READ_OBJ_BYTECODE);
	if (JS_IsException(value)) { goto exception; }
	value = JS_EvalFunction(ctx, value); /* Consumes the bytecode value. */
	if (JS_IsException(value)) { goto exception; }
	JS_FreeValue(ctx, value);
	while ((jobs = JS_ExecutePendingJob(runtime, &job_ctx)) > 0) {}
	if (jobs < 0) {
		fprintf(stderr, "[ajo] [error] runtime prelude job failed\n");
		dump_exception(job_ctx);
		return -1;
	}
	return 0;
exception:
	fprintf(stderr, "[ajo] [error] runtime prelude failed\n");
	dump_exception(ctx);
	return -1;
}
static int artifact_fail(const char *format, ...)
{
	va_list arguments;
	fputs("[ajo] [error] ", stderr);
	va_start(arguments, format); vfprintf(stderr, format, arguments); va_end(arguments);
	fputc('\n', stderr);
	return -1;
}
static uint8_t *read_file(const char *path, size_t limit, size_t *length)
{
	FILE *file = fopen(path, "rb");
	uint8_t *bytes = NULL;
	long size;
	if (!file || fseek(file, 0, SEEK_END) || (size = ftell(file)) < 0 ||
		(limit && (unsigned long)size > limit) || fseek(file, 0, SEEK_SET)) goto done;
	bytes = malloc((size_t)size + 1);
	if (!bytes || fread(bytes, 1, (size_t)size, file) != (size_t)size)
		{ free(bytes); bytes = NULL; goto done; }
	bytes[size] = 0; *length = (size_t)size;
done:
	if (file && fclose(file)) { free(bytes); bytes = NULL; }
	return bytes;
}
static char *artifact_path(const AjoArtifact *artifact, const char *file)
{
	size_t root_length = strlen(artifact->dir);
	size_t length = root_length + strlen(file) + 2;
	char *candidate = malloc(length), *path;
	if (!candidate) return NULL;
	snprintf(candidate, length, "%s/%s", artifact->dir, file);
	path = realpath(candidate, NULL); free(candidate);
	if (!path) return NULL;
	if (strncmp(path, artifact->dir, root_length) ||
		(strcmp(artifact->dir, "/") && path[root_length] && path[root_length] != '/')) {
		free(path); return NULL;
	}
	return path;
}
static int artifact_shape(JSContext *ctx, JSValueConst value,
	const char *const *fields, size_t count)
{
	JSPropertyEnum *properties = NULL;
	JSAtom atom;
	uint32_t length = 0;
	size_t field, index;
	int found, result = 0;
	if (!JS_IsObject(value) || JS_IsArray(value) || JS_IsProxy(value)) return 0;
	if (JS_GetOwnPropertyNames(ctx, &properties, &length, value, JS_GPN_STRING_MASK) < 0) return -1;
	if (length != count) goto done;
	for (field = 0; field < count; field++) {
		atom = JS_NewAtom(ctx, fields[field]);
		if (atom == JS_ATOM_NULL) { result = -1; goto done; }
		found = 0;
		for (index = 0; index < length; index++) found |= properties[index].atom == atom;
		JS_FreeAtom(ctx, atom);
		if (!found) goto done;
	}
	result = 1;
done:
	JS_FreePropertyEnum(ctx, properties, length);
	return result;
}
static int artifact_copy_string(JSContext *ctx, JSValueConst value, char **output)
{
	const char *text;
	size_t length;
	int result = 0;
	*output = NULL;
	if (!JS_IsString(value)) return 0;
	text = JS_ToCStringLen(ctx, &length, value);
	if (!text) return -1;
	if (length && length <= AJO_ARTIFACT_STRING_LIMIT && !memchr(text, '\0', length)) {
		*output = malloc(length + 1);
		if (!*output) { JS_ThrowOutOfMemory(ctx); result = -1; }
		else { memcpy(*output, text, length + 1); result = 1; }
	}
	JS_FreeCString(ctx, text);
	return result;
}
static int artifact_string(JSContext *ctx, JSValueConst object,
	const char *field, char **output)
{
	JSValue value = JS_GetPropertyStr(ctx, object, field);
	int result;
	*output = NULL;
	result = JS_IsException(value) ? -1 : artifact_copy_string(ctx, value, output);
	JS_FreeValue(ctx, value);
	return result;
}
static int artifact_file_valid(const char *file)
{
	const char *segment = file, *end;
	if (*file == '/' || strchr(file, '\\')) return 0;
	for (;;) {
		end = strchr(segment, '/');
		if ((end ? (size_t)(end - segment) : strlen(segment)) == 2 &&
			segment[0] == '.' && segment[1] == '.') return 0;
		if (!end) return 1;
		segment = end + 1;
	}
}
static int artifact_chunk_compare(const void *left, const void *right)
{
	return strcmp(((const AjoArtifactChunk *)left)->name,
		((const AjoArtifactChunk *)right)->name);
}
static int artifact_string_compare(const void *left, const void *right)
{
	return strcmp(*(const char *const *)left, *(const char *const *)right);
}
static AjoArtifactChunk *artifact_chunk(AjoArtifact *artifact, const char *name)
{
	AjoArtifactChunk key = {(char *)name, NULL, {0}};
	return bsearch(&key, artifact->chunks, artifact->chunk_count,
		sizeof(*artifact->chunks), artifact_chunk_compare);
}
static int artifact_capability(const AjoArtifact *artifact, const char *name)
{
	if (!artifact->capability_count) return 0;
	return bsearch(&name, artifact->capabilities, artifact->capability_count,
		sizeof(*artifact->capabilities), artifact_string_compare) != NULL;
}
static void artifact_free(AjoArtifact *artifact)
{
	size_t index;
	free(artifact->entry);
	for (index = 0; index < artifact->chunk_count; index++) {
		free(artifact->chunks[index].name); free(artifact->chunks[index].file);
	}
	for (index = 0; index < artifact->capability_count; index++) free(artifact->capabilities[index]);
	free(artifact->chunks); free(artifact->capabilities);
	free(artifact->dir);
	memset(artifact, 0, sizeof(*artifact));
}
static int artifact_load(JSContext *ctx, const char *dir, AjoArtifact *artifact)
{
	static const char *const manifest_fields[] = {"schema", "engine", "entry", "chunks", "capabilities"};
	static const char *const chunk_fields[] = {"name", "file", "sha256"};
	JSValue root = JS_UNDEFINED, value = JS_UNDEFINED, item = JS_UNDEFINED;
	char *path = NULL, *engine = NULL, *hash = NULL;
	char actual_hash[65];
	uint8_t *bytes = NULL;
	size_t length = 0, index;
	int64_t count;
	double schema;
	int valid, result = -1;
	artifact->dir = realpath(dir, NULL);
	if (!artifact->dir) { artifact_fail("cannot resolve artifact directory %s", dir); goto done; }
	path = artifact_path(artifact, "manifest.json");
	bytes = path ? read_file(path, AJO_MANIFEST_LIMIT, &length) : NULL;
	if (!bytes) { artifact_fail("cannot read artifact manifest %s", path ? path : dir); goto done; }
	root = JS_ParseJSON(ctx, (char *)bytes, length, path);
	free(bytes); bytes = NULL;
	if (JS_IsException(root)) { artifact_fail("invalid artifact manifest %s", path); dump_exception(ctx); goto done; }
	valid = artifact_shape(ctx, root, manifest_fields, sizeof(manifest_fields) / sizeof(*manifest_fields));
	if (valid <= 0) { artifact_fail("artifact manifest has invalid fields"); goto done; }
	value = JS_GetPropertyStr(ctx, root, "schema");
	if (!JS_IsNumber(value) || JS_ToFloat64(ctx, &schema, value) < 0 || schema != 1) {
		artifact_fail("artifact schema must be 1"); goto done;
	}
	JS_FreeValue(ctx, value); value = JS_UNDEFINED;
	valid = artifact_string(ctx, root, "engine", &engine);
	if (valid <= 0 || strcmp(engine, AJO_ENGINE_PIN)) {
		artifact_fail("artifact engine mismatch: expected %s", AJO_ENGINE_PIN); goto done;
	}
	valid = artifact_string(ctx, root, "entry", &artifact->entry);
	if (valid <= 0) { artifact_fail("artifact entry must be a non-empty string"); goto done; }
	value = JS_GetPropertyStr(ctx, root, "chunks");
	if (!JS_IsArray(value) || JS_GetLength(ctx, value, &count) < 0 || count < 1 || count > AJO_ARTIFACT_CHUNK_LIMIT) {
		artifact_fail("artifact chunks must be a non-empty bounded array"); goto done;
	}
	artifact->chunks = calloc((size_t)count, sizeof(*artifact->chunks));
	if (!artifact->chunks) {
		JS_ThrowOutOfMemory(ctx); artifact_fail("out of memory while loading artifact"); goto done;
	}
	artifact->chunk_count = (size_t)count;
	for (index = 0; index < artifact->chunk_count; index++) {
		item = JS_GetPropertyUint32(ctx, value, (uint32_t)index);
		valid = artifact_shape(ctx, item, chunk_fields, sizeof(chunk_fields) / sizeof(*chunk_fields));
		if (valid <= 0 || artifact_string(ctx, item, "name", &artifact->chunks[index].name) <= 0 ||
			artifact_string(ctx, item, "file", &artifact->chunks[index].file) <= 0 ||
			artifact_string(ctx, item, "sha256", &hash) <= 0) {
			artifact_fail("artifact chunk %zu has invalid fields", index); goto done;
		}
		if (!artifact_file_valid(artifact->chunks[index].file)) {
			artifact_fail("artifact chunk '%s' has unsafe file", artifact->chunks[index].name); goto done;
		}
		if (strlen(hash) != 64 || strspn(hash, "0123456789abcdef") != 64) {
			artifact_fail("artifact chunk '%s' has invalid sha256", artifact->chunks[index].name); goto done;
		}
		memcpy(artifact->chunks[index].hash, hash, 65); free(hash); hash = NULL;
		JS_FreeValue(ctx, item); item = JS_UNDEFINED;
	}
	JS_FreeValue(ctx, value); value = JS_UNDEFINED;
	qsort(artifact->chunks, artifact->chunk_count, sizeof(*artifact->chunks), artifact_chunk_compare);
	for (index = 1; index < artifact->chunk_count; index++)
		if (!strcmp(artifact->chunks[index - 1].name, artifact->chunks[index].name)) {
			artifact_fail("duplicate artifact chunk name '%s'", artifact->chunks[index].name); goto done;
		}
	if (!artifact_chunk(artifact, artifact->entry)) { artifact_fail("artifact entry is not in chunks"); goto done; }
	value = JS_GetPropertyStr(ctx, root, "capabilities");
	if (!JS_IsArray(value) || JS_GetLength(ctx, value, &count) < 0 || count < 0 || count > AJO_ARTIFACT_CAPABILITY_LIMIT) {
		artifact_fail("artifact capabilities must be a bounded array"); goto done;
	}
	artifact->capabilities = count ? calloc((size_t)count, sizeof(*artifact->capabilities)) : NULL;
	if (count && !artifact->capabilities) {
		JS_ThrowOutOfMemory(ctx); artifact_fail("out of memory while loading artifact"); goto done;
	}
	artifact->capability_count = (size_t)count;
	for (index = 0; index < artifact->capability_count; index++) {
		item = JS_GetPropertyUint32(ctx, value, (uint32_t)index);
		if (artifact_copy_string(ctx, item, &artifact->capabilities[index]) <= 0 ||
			strncmp(artifact->capabilities[index], "runtime:", 8) ||
			!artifact->capabilities[index][8]) {
			artifact_fail("artifact capability %zu is invalid", index); goto done;
		}
		if (index && strcmp(artifact->capabilities[index - 1], artifact->capabilities[index]) >= 0) {
			artifact_fail("artifact capabilities must be sorted and unique"); goto done;
		}
		JS_FreeValue(ctx, item); item = JS_UNDEFINED;
	}
	JS_FreeValue(ctx, value); value = JS_UNDEFINED;
	free(path); path = NULL;
	for (index = 0; index < artifact->chunk_count; index++) {
		path = artifact_path(artifact, artifact->chunks[index].file);
		bytes = path ? read_file(path, 0, &length) : NULL;
		if (!bytes) {
			artifact_fail("artifact chunk '%s' is missing", artifact->chunks[index].name); goto done;
		}
		ajo_sha256_hex(bytes, length, actual_hash);
		free(bytes); bytes = NULL; free(path); path = NULL;
		if (strcmp(actual_hash, artifact->chunks[index].hash)) {
			artifact_fail("artifact chunk '%s' hash mismatch", artifact->chunks[index].name); goto done;
		}
	}
	result = 0;
done:
	free(bytes); free(path); free(engine); free(hash);
	JS_FreeValue(ctx, item); JS_FreeValue(ctx, value); JS_FreeValue(ctx, root);
	if (result) artifact_free(artifact);
	return result;
}
static JSModuleDef *load_module(JSContext *ctx, const char *name, void *opaque)
{
	AjoArtifact *artifact = opaque;
	AjoArtifactChunk *chunk;
	size_t index;
	char *path;
	size_t length;
	uint8_t *bytes;
	JSValue value;
	JSModuleDef *module;
	if (!strncmp(name, "runtime:", 8) && strcmp(name, AJO_NET_MODULE) &&
		!artifact_capability(artifact, name)) {
		JS_ThrowReferenceError(ctx, "undeclared capability '%s'", name);
		return NULL;
	}
	/* P4: tighten fetch capability. runtime:net is exempt for the host-trusted prelude. */
	for (index = 0; index < sizeof(runtime_modules) / sizeof(*runtime_modules); index++) {
		if (!strcmp(name, runtime_modules[index].name)) {
			module = runtime_modules[index].init(ctx);
			return !module || add_runtime_exports(ctx, module, runtime_modules[index].exports) < 0 ? NULL : module;
		}
	}
	if (!strncmp(name, "runtime:", 8)) {
		JS_ThrowReferenceError(ctx, "unknown runtime module '%s'", name);
		return NULL;
	}
	chunk = artifact_chunk(artifact, name);
	if (!chunk) { JS_ThrowReferenceError(ctx, "artifact has no chunk for module '%s'", name); return NULL; }
	path = artifact_path(artifact, chunk->file);
	if (!path) { JS_ThrowReferenceError(ctx, "cannot resolve artifact module '%s'", name); return NULL; }
	bytes = read_file(path, 0, &length);
	if (!bytes) { JS_ThrowReferenceError(ctx, "cannot read artifact module '%s'", path);
		free(path); return NULL; }
	value = JS_ReadObject(ctx, bytes, length, JS_READ_OBJ_BYTECODE);
	free(bytes);
	if (JS_IsException(value)) { free(path); return NULL; }
	if (!JS_IsModule(value)) { JS_FreeValue(ctx, value);
		JS_ThrowTypeError(ctx, "artifact module '%s' is not a module", path); free(path); return NULL; }
	module = JS_VALUE_GET_PTR(value);
	JS_FreeValue(ctx, value); free(path);
	return module;
}
static JSValue console_write(JSContext *ctx, JSValueConst this_value, int argc,
	JSValueConst *argv, int magic)
{
	FILE *stream = magic ? stderr : stdout;
	int i;
	(void)this_value;
	for (i = 0; i < argc; i++) {
		const char *text = JS_ToCString(ctx, argv[i]);
		if (!text) return JS_EXCEPTION;
		if ((i && fputc(' ', stream) == EOF) || fputs(text, stream) == EOF) {
			JS_FreeCString(ctx, text); return JS_ThrowInternalError(ctx, "console write failed");
		}
		JS_FreeCString(ctx, text);
	}
	if (fputc('\n', stream) == EOF || fflush(stream) == EOF)
		return JS_ThrowInternalError(ctx, "console write failed");
	return JS_UNDEFINED;
}
static const JSCFunctionListEntry console_functions[] = {
	JS_CFUNC_MAGIC_DEF("log", 1, console_write, 0), JS_CFUNC_MAGIC_DEF("error", 1, console_write, 1),
};
static JSValue ajo_encode_utf8(JSContext *ctx, JSValueConst this_value, int argc,
	JSValueConst *argv)
{
	const char *text; size_t length; JSValue result; (void)this_value;
	if (argc != 1 || !JS_IsString(argv[0])) {
		return JS_ThrowTypeError(ctx, "encodeUtf8 requires a string");
	}
	text = JS_ToCStringLen(ctx, &length, argv[0]);
	if (!text) { return JS_EXCEPTION; }
	result = JS_NewUint8ArrayCopy(ctx, (const uint8_t *)text, length);
	JS_FreeCString(ctx, text); return result;
}
static JSValue ajo_decode_utf8(JSContext *ctx, JSValueConst this_value, int argc,
	JSValueConst *argv)
{
	const uint8_t *bytes; size_t length; (void)this_value;
	if (argc != 1 || JS_GetTypedArrayType(argv[0]) != JS_TYPED_ARRAY_UINT8) {
		return JS_ThrowTypeError(ctx, "decodeUtf8 requires a Uint8Array");
	}
	bytes = JS_GetUint8Array(ctx, &length, argv[0]);
	if (!bytes && length) { return JS_EXCEPTION; }
	return JS_NewStringLen(ctx, (const char *)(bytes ? bytes : (const uint8_t *)""), length);
}
static const JSCFunctionListEntry ajo_native_functions[] = {
	JS_CFUNC_DEF("encodeUtf8", 1, ajo_encode_utf8),
	JS_CFUNC_DEF("decodeUtf8", 1, ajo_decode_utf8),
};
int main(int argc, char **argv)
{
	JSRuntime *runtime = NULL;
	JSContext *ctx = NULL, *job_ctx;
	AjoLoop *loop = NULL;
	JSValue global = JS_UNDEFINED, console = JS_UNDEFINED, natives = JS_UNDEFINED;
	JSValue entry = JS_UNDEFINED;
	JSValue result = JS_UNDEFINED;
	AjoArtifact artifact = {0};
	AjoArtifactChunk *entry_chunk;
	char *path = NULL;
	uint8_t *bytes = NULL;
	size_t length;
	int jobs, loop_status, status = 1;
	JSPromiseStateEnum state;
	if (argc < 2) { fprintf(stderr, "usage: ajo <artifact-dir> [args...]\n"); return 1; }
	runtime = JS_NewRuntime();
	ctx = runtime ? JS_NewContextRaw(runtime) : NULL;
	if (!ctx) goto system_error;
	loop = ajo_loop_new(runtime);
	if (!loop) goto loop_error;
	if (JS_AddIntrinsicBaseObjects(ctx) || JS_AddIntrinsicDate(ctx) ||
		JS_AddIntrinsicRegExp(ctx) || JS_AddIntrinsicJSON(ctx) ||
		JS_AddIntrinsicProxy(ctx) || JS_AddIntrinsicMapSet(ctx) ||
		JS_AddIntrinsicTypedArrays(ctx) || JS_AddIntrinsicPromise(ctx)) goto exception;
	if (artifact_load(ctx, argv[1], &artifact) < 0) goto done;
	JS_SetModuleLoaderFunc(runtime, NULL, load_module, &artifact);
	ajo_timers_install(loop, ctx);
	if (JS_HasException(ctx)) goto exception;
	if (ajo_app_configure(ctx, argv[1], argv + 2, argc - 2) < 0) goto exception;
	global = JS_GetGlobalObject(ctx); console = JS_NewObject(ctx);
	if (JS_IsException(global) || JS_IsException(console) ||
		JS_SetPropertyFunctionList(ctx, console, console_functions, 2)) goto exception;
	jobs = JS_SetPropertyStr(ctx, global, "console", console);
	console = JS_UNDEFINED; /* JS_SetPropertyStr consumes console. */
	if (jobs < 0) goto exception;
	natives = JS_NewObject(ctx);
	if (JS_IsException(natives) || JS_SetPropertyFunctionList(ctx, natives,
		ajo_native_functions, 2) < 0) goto exception;
	jobs = JS_SetPropertyStr(ctx, global, "__ajo", natives);
	natives = JS_UNDEFINED; /* JS_SetPropertyStr consumes the natives object. */
	if (jobs < 0) goto exception;
	if (ajo_run_prelude(runtime, ctx) < 0) { goto done; }
	entry_chunk = artifact_chunk(&artifact, artifact.entry);
	path = artifact_path(&artifact, entry_chunk->file);
	bytes = path ? read_file(path, 0, &length) : NULL;
	if (!bytes) { artifact_fail("artifact entry chunk '%s' is missing", artifact.entry); goto done; }
	entry = JS_ReadObject(ctx, bytes, length, JS_READ_OBJ_BYTECODE);
	free(bytes); bytes = NULL;
	if (JS_IsException(entry)) goto exception;
	if (!JS_IsModule(entry)) { JS_ThrowTypeError(ctx, "entry '%s' is not a module", path); goto exception; }
	if (JS_ResolveModule(ctx, entry) < 0) goto exception;
	result = JS_EvalFunction(ctx, entry);
	entry = JS_UNDEFINED; /* JS_EvalFunction consumes entry. */
	if (JS_IsException(result)) goto exception;
	while ((jobs = JS_ExecutePendingJob(runtime, &job_ctx)) > 0) {}
	if (jobs < 0) { dump_exception(job_ctx); goto done; }
	loop_status = ajo_loop_run(loop, ctx);
	if (loop_status < 0) goto loop_error;
	if (loop_status == 2) { fprintf(stderr, "[ajo] [error] shutdown deadline exceeded\n"); fflush(stderr); _Exit(2); }
	state = JS_PromiseState(ctx, result);
	if (state == JS_PROMISE_PENDING) {
		fprintf(stderr, "[ajo] [error] artifact did not settle\n"); goto done; }
	if (state == JS_PROMISE_REJECTED) {
		JS_Throw(ctx, JS_PromiseResult(ctx, result)); goto exception; }
	status = 0; goto done;
system_error:
	fprintf(stderr, "[ajo] [error] out of memory\n"); goto done;
loop_error:
	fprintf(stderr, "[ajo] [error] event loop failure\n"); goto done;
exception:
	dump_exception(ctx);
done:
	free(bytes); free(path);
	if (ctx) ajo_app_cleanup(ctx);
	ajo_pool_shared_free();
	ajo_loop_free(loop);
	if (ctx) {
		JS_FreeValue(ctx, result); JS_FreeValue(ctx, entry);
		JS_FreeValue(ctx, natives); JS_FreeValue(ctx, console); JS_FreeValue(ctx, global);
		JS_FreeContext(ctx);
	}
	if (runtime) JS_FreeRuntime(runtime);
	artifact_free(&artifact);
	return status;
}
