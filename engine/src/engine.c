#define _GNU_SOURCE 1
#include <errno.h>
#include <fcntl.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>
#include "quickjs.h"
#include "artifact.h"
#include "context.h"
#include "loop.h"
#include "pool.h"
#include "runtime.internal.h"
#include "sha256.h"
#include "prelude.h"
#include "modules.h"
AJO_DEFINE_RUNTIME_EXPORTS
typedef struct { const char *name; AjoRuntimeModuleInit *init; const char *const *exports; } RuntimeModule;
#define AJO_RUNTIME_ENTRY(name, init, exports) { name, init, exports },
static const RuntimeModule runtime_modules[] = {
	AJO_RUNTIME_MODULES(AJO_RUNTIME_ENTRY)
};
#undef AJO_RUNTIME_ENTRY
typedef struct { const char *name; int supported; } ArtifactFeature;
#define AJO_FEATURE_ENTRY(identifier, name, supported) {name, supported},
static const ArtifactFeature artifact_features[] = {
	AJO_ARTIFACT_FEATURES(AJO_FEATURE_ENTRY)
};
#undef AJO_FEATURE_ENTRY
#define AJO_MANIFEST_LIMIT (1024 * 1024)
typedef struct { char *name, *file; char hash[65]; } AjoArtifactChunk;
typedef struct {
	char *dir;
	char *entry;
	AjoArtifactChunk *chunks;
	size_t chunk_count;
	char **capabilities;
	size_t capability_count;
	char **fs_roots;
	size_t fs_root_count;
	char **ipc_pipes;
	size_t ipc_pipe_count;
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
	/* O_NONBLOCK so a FIFO planted in the artifact dir returns instead of
	   hanging startup; the fstat then refuses anything but a regular file. */
	int fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
	uint8_t *bytes = NULL; struct stat info; size_t done = 0, size;
	if (fd < 0) return NULL;
	if (fstat(fd, &info) < 0 || !S_ISREG(info.st_mode) || info.st_size < 0 ||
		(limit && (uint64_t)info.st_size > limit)) { close(fd); return NULL; }
	size = (size_t)info.st_size;
	bytes = malloc(size + 1);
	if (!bytes) { close(fd); return NULL; }
	while (done < size) {
		ssize_t got = read(fd, bytes + done, size - done);
		if (got < 0 && errno == EINTR) continue;
		if (got <= 0) { free(bytes); close(fd); return NULL; }
		done += (size_t)got;
	}
	bytes[size] = 0; *length = size; close(fd);
	return bytes;
}
static void artifact_hash_hex(const uint8_t *bytes, size_t length, char out[65])
{
	static const char hex[] = "0123456789abcdef"; uint8_t digest[32]; AjoSha256 sha; size_t index;
	ajo_sha256_init(&sha); ajo_sha256_update(&sha, bytes, length); ajo_sha256_final(&sha, digest);
	for (index = 0; index < 32; index++) { out[index * 2] = hex[digest[index] >> 4]; out[index * 2 + 1] = hex[digest[index] & 15]; }
	out[64] = 0;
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
	if (!*file || *file == '/' || strchr(file, '\\')) return 0;
	for (;;) {
		size_t length; end = strchr(segment, '/'); length = end ? (size_t)(end - segment) : strlen(segment);
		if (!length || (length == 1 && segment[0] == '.') ||
			(length == 2 && segment[0] == '.' && segment[1] == '.')) return 0;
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
static int artifact_environment_name(const char *name)
{
	const unsigned char *byte = (const unsigned char *)name;
	if (!(byte[0] == '_' || (byte[0] >= 'A' && byte[0] <= 'Z') ||
		(byte[0] >= 'a' && byte[0] <= 'z'))) return 0;
	for (byte++; *byte; byte++) if (!(*byte == '_' || (*byte >= 'A' && *byte <= 'Z') ||
		(*byte >= 'a' && *byte <= 'z') || (*byte >= '0' && *byte <= '9'))) return 0;
	return 1;
}
static int artifact_absolute_path(const char *path)
{
	const char *segment, *end;
	size_t length;
	if (path[0] != '/' || strchr(path, '\\')) return 0;
	if (!path[1]) return 1;
	for (segment = path + 1;; segment = end + 1) {
		end = strchr(segment, '/');
		length = end ? (size_t)(end - segment) : strlen(segment);
		if (!length || (length == 1 && segment[0] == '.') ||
			(length == 2 && segment[0] == '.' && segment[1] == '.')) return 0;
		if (!end) return 1;
	}
}
static void artifact_strings_free(char **items, size_t count)
{
	size_t index; for (index = 0; index < count; index++) free(items[index]); free(items);
}
static int artifact_paths(JSContext *ctx, JSValueConst object, const char *field,
	char ***output, size_t *count, int directories)
{
	JSValue value = JS_GetPropertyStr(ctx, object, field), item = JS_UNDEFINED;
	int64_t length;
	size_t index;
	*output = NULL; *count = 0;
	if (!JS_IsArray(value) || JS_GetLength(ctx, value, &length) < 0 || length < 0 ||
		length > AJO_ARTIFACT_CAPABILITY_LIMIT) goto failed;
	*output = length ? calloc((size_t)length, sizeof(**output)) : NULL;
	if (length && !*output) goto failed;
	*count = (size_t)length;
	for (index = 0; index < *count; index++) {
		item = JS_GetPropertyUint32(ctx, value, (uint32_t)index);
		if (artifact_copy_string(ctx, item, &(*output)[index]) <= 0 ||
			!artifact_absolute_path((*output)[index]) ||
			(index && strcmp((*output)[index - 1], (*output)[index]) >= 0)) goto failed;
		JS_FreeValue(ctx, item); item = JS_UNDEFINED;
	}
	if (directories) for (index = 0; index < *count; index++) {
		char *resolved = realpath((*output)[index], NULL); struct stat info;
		if (!resolved || strcmp(resolved, (*output)[index]) ||
			stat(resolved, &info) < 0 || !S_ISDIR(info.st_mode)) {
			free(resolved); goto failed;
		}
		free(resolved);
	}
	JS_FreeValue(ctx, value); return 0;
failed:
	JS_FreeValue(ctx, item); JS_FreeValue(ctx, value); return -1;
}
static int artifact_names(JSContext *ctx, JSValueConst object, const char *field,
	char ***output, size_t *count)
{
	JSValue value = JS_GetPropertyStr(ctx, object, field), item = JS_UNDEFINED;
	int64_t length; size_t index, prior; *output = NULL; *count = 0;
	if (!JS_IsArray(value) || JS_GetLength(ctx, value, &length) < 0 || length < 0 ||
		length > AJO_ARTIFACT_CAPABILITY_LIMIT) goto failed;
	*output = length ? calloc((size_t)length, sizeof(**output)) : NULL;
	if (length && !*output) { goto failed; }
	*count = (size_t)length;
	for (index = 0; index < *count; index++) {
		item = JS_GetPropertyUint32(ctx, value, (uint32_t)index);
		if (artifact_copy_string(ctx, item, &(*output)[index]) <= 0 ||
			!artifact_environment_name((*output)[index])) goto failed;
		for (prior = 0; prior < index; prior++) if (!strcmp((*output)[prior], (*output)[index])) goto failed;
		JS_FreeValue(ctx, item); item = JS_UNDEFINED;
	}
	JS_FreeValue(ctx, value); return 0;
failed:
	JS_FreeValue(ctx, item); JS_FreeValue(ctx, value); return -1;
}
static int artifact_sorted_strings(JSContext *ctx, JSValueConst object,
	const char *field, size_t limit, char ***output, size_t *count)
{
	JSValue value = JS_GetPropertyStr(ctx, object, field), item = JS_UNDEFINED;
	int64_t length;
	size_t index;
	*output = NULL; *count = 0;
	if (!JS_IsArray(value) || JS_GetLength(ctx, value, &length) < 0 ||
		length < 0 || (uint64_t)length > limit) goto failed;
	*output = length ? calloc((size_t)length, sizeof(**output)) : NULL;
	if (length && !*output) goto failed;
	*count = (size_t)length;
	for (index = 0; index < *count; index++) {
		item = JS_GetPropertyUint32(ctx, value, (uint32_t)index);
		if (artifact_copy_string(ctx, item, &(*output)[index]) <= 0 ||
			(index && strcmp((*output)[index - 1], (*output)[index]) >= 0)) goto failed;
		JS_FreeValue(ctx, item); item = JS_UNDEFINED;
	}
	JS_FreeValue(ctx, value); return 0;
failed:
	JS_FreeValue(ctx, item); JS_FreeValue(ctx, value); return -1;
}
static int artifact_feature_mask(JSContext *ctx, JSValueConst object,
	const char *field, uint32_t *mask)
{
	char **items = NULL;
	size_t count = 0, feature, index;
	int result = -1;
	*mask = 0;
	if (artifact_sorted_strings(ctx, object, field, AJO_FEATURE_COUNT,
		&items, &count)) goto done;
	for (index = 0; index < count; index++) {
		for (feature = 0; feature < AJO_FEATURE_COUNT; feature++)
			if (!strcmp(items[index], artifact_features[feature].name)) break;
		if (feature == AJO_FEATURE_COUNT) goto done;
		*mask |= (uint32_t)1 << feature;
	}
	result = 0;
done:
	artifact_strings_free(items, count);
	return result;
}
static int artifact_runtime_known(const char *name)
{
	size_t index; for (index = 0; index < sizeof(runtime_modules) / sizeof(*runtime_modules); index++)
		if (!strcmp(name, runtime_modules[index].name)) return 1;
	return 0;
}
static int artifact_verify_file(const AjoArtifact *artifact, const char *file,
	const char *label, const char hash[65], uint64_t size, int check_size)
{
	static const char hex[] = "0123456789abcdef"; char actual[65]; uint8_t bytes[8192], digest[32];
	char *path = artifact_path(artifact, file);
	/* O_NONBLOCK so a FIFO cannot hang this open; fstat then rejects it. */
	int fd = path ? open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC) : -1;
	FILE *stream = NULL; struct stat info; AjoSha256 sha; size_t count, index; int failed = fd < 0;
	if (!failed && (fstat(fd, &info) < 0 || !S_ISREG(info.st_mode) || info.st_size < 0 ||
		(check_size && (uint64_t)info.st_size != size))) { failed = 1; }
	if (!failed) { stream = fdopen(fd, "rb"); if (stream) { fd = -1; } else { failed = 1; } }
	if (fd >= 0) { close(fd); }
	if (failed) { artifact_fail("artifact %s '%s' is missing or has wrong size", label, file); goto done; }
	ajo_sha256_init(&sha); while ((count = fread(bytes, 1, sizeof(bytes), stream)) > 0) ajo_sha256_update(&sha, bytes, count);
	if (ferror(stream)) { artifact_fail("cannot read artifact %s '%s'", label, file); failed = 1; goto done; }
	ajo_sha256_final(&sha, digest); for (index = 0; index < 32; index++) { actual[index * 2] = hex[digest[index] >> 4]; actual[index * 2 + 1] = hex[digest[index] & 15]; } actual[64] = 0;
	if (strcmp(actual, hash)) { artifact_fail("artifact %s '%s' hash mismatch", label, file); failed = 1; }
done:
	if (stream && fclose(stream)) { artifact_fail("cannot close artifact %s '%s'", label, file); failed = 1; }
	free(path); return failed ? -1 : 0;
}
/* Reads a chunk and verifies its bytes against the manifest hash before the
   caller executes them. The startup pass hashed the same files, but a chunk
   is re-read from disk here at (dynamic) load time; hashing on every read
   closes the window between verification and use. */
static uint8_t *artifact_read_verified(const AjoArtifact *artifact,
	const AjoArtifactChunk *chunk, size_t *length)
{
	char *path = artifact_path(artifact, chunk->file); uint8_t *bytes; char actual[65];
	if (!path) return NULL;
	bytes = read_file(path, 0, length); free(path);
	if (!bytes) return NULL;
	artifact_hash_hex(bytes, *length, actual);
	if (strcmp(actual, chunk->hash)) { free(bytes); return NULL; }
	return bytes;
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
	artifact_strings_free(artifact->fs_roots, artifact->fs_root_count);
	artifact_strings_free(artifact->ipc_pipes, artifact->ipc_pipe_count);
	free(artifact->chunks); free(artifact->capabilities);
	free(artifact->dir);
	memset(artifact, 0, sizeof(*artifact));
}
static int artifact_load(JSContext *ctx, const char *dir, AjoArtifact *artifact)
{
	static const char *const manifest_fields[] = {"schema", "engine", "entry", "chunks", "capabilities", "client", "env", "data", "fs", "ipc", "migrations", "evidence"};
	static const char *const chunk_fields[] = {"name", "file", "sha256"};
	static const char *const client_fields[] = {"root", "assets"}, *const asset_fields[] = {"file", "size", "sha256"};
	static const char *const env_fields[] = {"required", "optional"}, *const data_fields[] = {"required"};
	static const char *const fs_fields[] = {"roots"}, *const ipc_fields[] = {"pipes"};
	static const char *const migration_fields[] = {"name", "module"};
	static const char *const evidence_fields[] = {"schema", "imports", "globals", "opcodes", "features", "uncertainty", "sidecar"};
	static const char *const feature_fields[] = {"required", "absent", "uncertain"};
	static const char *const sidecar_fields[] = {"file", "sha256"};
	JSValue root = JS_UNDEFINED, value = JS_UNDEFINED, item = JS_UNDEFINED,
		scan_value = JS_UNDEFINED;
	char *path = NULL, *engine = NULL, *hash = NULL, *name = NULL,
		*module = NULL, *client_root = NULL, *sidecar = NULL;
	char **names = NULL, **other_names = NULL;
	uint8_t *bytes = NULL;
	size_t length = 0, index, prior, name_count = 0, other_count = 0;
	uint32_t required_features, absent_features, uncertain_features, feature_mask;
	int64_t count;
	double schema, declared_size;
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
	if (valid <= 0) {
		value = JS_GetPropertyStr(ctx, root, "schema");
		if (JS_IsNumber(value) && JS_ToFloat64(ctx, &schema, value) >= 0 &&
			(schema == 1 || schema == 2))
			artifact_fail("artifact schema %.0f is unsupported; expected 3", schema);
		else artifact_fail("artifact manifest has invalid fields");
		goto done;
	}
	value = JS_GetPropertyStr(ctx, root, "schema");
	if (!JS_IsNumber(value) || JS_ToFloat64(ctx, &schema, value) < 0 || schema != 3) {
		artifact_fail("artifact schema must be 3"); goto done;
	}
	JS_FreeValue(ctx, value); value = JS_UNDEFINED;
	valid = artifact_string(ctx, root, "engine", &engine);
	if (valid <= 0 || strcmp(engine, AJO_ENGINE_PIN)) {
		artifact_fail("artifact engine mismatch: expected %s", AJO_ENGINE_PIN); goto done;
	}
	value = JS_GetPropertyStr(ctx, root, "evidence");
	if (artifact_shape(ctx, value, evidence_fields,
		sizeof(evidence_fields) / sizeof(*evidence_fields)) != 1) {
		artifact_fail("artifact evidence has invalid fields"); goto done;
	}
	item = JS_GetPropertyStr(ctx, value, "schema");
	if (!JS_IsNumber(item) || JS_ToFloat64(ctx, &schema, item) < 0 || schema != 1) {
		artifact_fail("artifact evidence schema must be 1"); goto done;
	}
	JS_FreeValue(ctx, item); item = JS_UNDEFINED;
	if (artifact_sorted_strings(ctx, value, "imports", AJO_ARTIFACT_ITEM_LIMIT,
		&names, &name_count)) { artifact_fail("artifact evidence imports are invalid"); goto done; }
	artifact_strings_free(names, name_count); names = NULL; name_count = 0;
	if (artifact_sorted_strings(ctx, value, "globals", AJO_ARTIFACT_ITEM_LIMIT,
		&names, &name_count)) { artifact_fail("artifact evidence globals are invalid"); goto done; }
	artifact_strings_free(names, name_count); names = NULL; name_count = 0;
	if (artifact_sorted_strings(ctx, value, "opcodes", AJO_ARTIFACT_ITEM_LIMIT,
		&names, &name_count)) { artifact_fail("artifact evidence opcodes are invalid"); goto done; }
	artifact_strings_free(names, name_count); names = NULL; name_count = 0;
	if (artifact_sorted_strings(ctx, value, "uncertainty", AJO_ARTIFACT_ITEM_LIMIT,
		&names, &name_count)) { artifact_fail("artifact evidence uncertainty is invalid"); goto done; }
	artifact_strings_free(names, name_count); names = NULL; name_count = 0;
	scan_value = JS_GetPropertyStr(ctx, value, "features");
	if (artifact_shape(ctx, scan_value, feature_fields, 3) != 1) {
		artifact_fail("artifact evidence features have invalid fields"); goto done;
	}
	if (artifact_feature_mask(ctx, scan_value, "required", &required_features)) {
		artifact_fail("artifact evidence required features are invalid"); goto done;
	}
	if (artifact_feature_mask(ctx, scan_value, "absent", &absent_features)) {
		artifact_fail("artifact evidence absent features are invalid"); goto done;
	}
	if (artifact_feature_mask(ctx, scan_value, "uncertain", &uncertain_features)) {
		artifact_fail("artifact evidence uncertain features are invalid"); goto done;
	}
	feature_mask = required_features | absent_features | uncertain_features;
	if ((required_features & absent_features) ||
		(required_features & uncertain_features) ||
		(absent_features & uncertain_features) ||
		feature_mask != (((uint32_t)1 << AJO_FEATURE_COUNT) - 1)) {
		artifact_fail("artifact evidence feature states must cover each feature exactly once"); goto done;
	}
	for (index = 0; index < AJO_FEATURE_COUNT; index++)
		if ((required_features & ((uint32_t)1 << index)) &&
			!artifact_features[index].supported) {
			artifact_fail("artifact requires unsupported feature '%s'",
				artifact_features[index].name); goto done;
		}
	JS_FreeValue(ctx, scan_value); scan_value = JS_GetPropertyStr(ctx, value, "sidecar");
	if (artifact_shape(ctx, scan_value, sidecar_fields, 2) != 1 ||
		artifact_string(ctx, scan_value, "file", &sidecar) <= 0 ||
		strcmp(sidecar, "scan.json") ||
		artifact_string(ctx, scan_value, "sha256", &hash) <= 0 ||
		strlen(hash) != 64 || strspn(hash, "0123456789abcdef") != 64) {
		artifact_fail("artifact evidence sidecar is invalid"); goto done;
	}
	if (artifact_verify_file(artifact, sidecar, "scan sidecar", hash, 0, 0)) goto done;
	free(hash); hash = NULL; free(sidecar); sidecar = NULL;
	JS_FreeValue(ctx, scan_value); scan_value = JS_UNDEFINED;
	JS_FreeValue(ctx, value); value = JS_UNDEFINED;
	valid = artifact_string(ctx, root, "entry", &artifact->entry);
	if (valid <= 0) { artifact_fail("artifact entry must be a non-empty string"); goto done; }
	value = JS_GetPropertyStr(ctx, root, "chunks");
	if (!JS_IsArray(value) || JS_GetLength(ctx, value, &count) < 0 || count < 1 || count > AJO_ARTIFACT_ITEM_LIMIT) {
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
			!artifact->capabilities[index][8] || !artifact_runtime_known(artifact->capabilities[index])) {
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
		if (artifact_verify_file(artifact, artifact->chunks[index].file,
			artifact->chunks[index].name, artifact->chunks[index].hash, 0, 0)) goto done;
	}
	value = JS_GetPropertyStr(ctx, root, "client");
	if (!JS_IsNull(value)) {
		if (artifact_shape(ctx, value, client_fields, 2) != 1 ||
			artifact_string(ctx, value, "root", &client_root) <= 0 ||
			!artifact_file_valid(client_root) || strchr(client_root, '/')) { artifact_fail("artifact client is invalid"); goto done; }
		item = JS_GetPropertyStr(ctx, value, "assets");
		if (!JS_IsArray(item) || JS_GetLength(ctx, item, &count) < 0 || count < 0 || count > AJO_ARTIFACT_ITEM_LIMIT) { artifact_fail("artifact client assets are invalid"); goto done; }
		names = count ? calloc((size_t)count, sizeof(*names)) : NULL; if (count && !names) goto done; name_count = (size_t)count;
		for (index = 0; index < name_count; index++) {
			JSValue asset = JS_GetPropertyUint32(ctx, item, (uint32_t)index), size_value;
			if (artifact_shape(ctx, asset, asset_fields, 3) != 1 || artifact_string(ctx, asset, "file", &name) <= 0 ||
				artifact_string(ctx, asset, "sha256", &hash) <= 0 || !artifact_file_valid(name) ||
				strncmp(name, client_root, strlen(client_root)) || name[strlen(client_root)] != '/' || !name[strlen(client_root) + 1] ||
				strlen(hash) != 64 || strspn(hash, "0123456789abcdef") != 64) { JS_FreeValue(ctx, asset); artifact_fail("artifact client asset %zu is invalid", index); goto done; }
			size_value = JS_GetPropertyStr(ctx, asset, "size"); valid = JS_IsNumber(size_value) && JS_ToFloat64(ctx, &declared_size, size_value) >= 0 &&
				declared_size >= 0 && declared_size <= 9007199254740991.0 && declared_size == (double)(uint64_t)declared_size;
			JS_FreeValue(ctx, size_value); JS_FreeValue(ctx, asset); if (!valid || artifact_verify_file(artifact, name, "client asset", hash, (uint64_t)declared_size, 1)) goto done;
			for (prior = 0; prior < index; prior++) if (!strcmp(names[prior], name)) { artifact_fail("duplicate artifact client asset '%s'", name); goto done; }
			names[index] = name; name = NULL; free(hash); hash = NULL;
		}
		JS_FreeValue(ctx, item); item = JS_UNDEFINED; artifact_strings_free(names, name_count); names = NULL; name_count = 0;
	}
	JS_FreeValue(ctx, value); value = JS_GetPropertyStr(ctx, root, "env");
	if (artifact_shape(ctx, value, env_fields, 2) != 1 || artifact_names(ctx, value, "required", &names, &name_count) ||
		artifact_names(ctx, value, "optional", &other_names, &other_count)) { artifact_fail("artifact env is invalid"); goto done; }
	for (index = 0; index < name_count; index++) for (prior = 0; prior < other_count; prior++) if (!strcmp(names[index], other_names[prior])) { artifact_fail("artifact env name '%s' is both required and optional", names[index]); goto done; }
	/* Enforce required env at startup: a runtime that reports ready then fails
	   a request because a declared variable is absent violates fail-closed. */
	for (index = 0; index < name_count; index++) {
		const char *present = getenv(names[index]);
		if (!present || !*present) { artifact_fail("artifact requires environment variable '%s'", names[index]); goto done; }
	}
	artifact_strings_free(names, name_count); names = NULL; name_count = 0; artifact_strings_free(other_names, other_count); other_names = NULL; other_count = 0;
	JS_FreeValue(ctx, value); value = JS_GetPropertyStr(ctx, root, "data");
	if (artifact_shape(ctx, value, data_fields, 1) != 1) { artifact_fail("artifact data is invalid"); goto done; }
	JS_FreeValue(ctx, item); item = JS_GetPropertyStr(ctx, value, "required");
	if (!JS_IsBool(item)) { artifact_fail("artifact data.required must be boolean"); goto done; }
	if (JS_ToBool(ctx, item)) {
		const char *configured = getenv("AJO_DATA"); char *resolved = configured && *configured ? realpath(configured, NULL) : NULL; struct stat info;
		if (!resolved || stat(resolved, &info) < 0 || !S_ISDIR(info.st_mode)) { free(resolved); artifact_fail("artifact requires a valid data root through AJO_DATA"); goto done; }
		free(resolved);
	}
	JS_FreeValue(ctx, item); item = JS_UNDEFINED; JS_FreeValue(ctx, value); value = JS_GetPropertyStr(ctx, root, "fs");
	if (artifact_shape(ctx, value, fs_fields, 1) != 1 ||
		artifact_paths(ctx, value, "roots", &artifact->fs_roots, &artifact->fs_root_count, 1)) {
		artifact_fail("artifact fs roots are invalid or unavailable"); goto done;
	}
	JS_FreeValue(ctx, value); value = JS_GetPropertyStr(ctx, root, "ipc");
	if (artifact_shape(ctx, value, ipc_fields, 1) != 1 ||
		artifact_paths(ctx, value, "pipes", &artifact->ipc_pipes, &artifact->ipc_pipe_count, 0)) {
		artifact_fail("artifact ipc pipes are invalid"); goto done;
	}
	JS_FreeValue(ctx, value); value = JS_GetPropertyStr(ctx, root, "migrations");
	if (!JS_IsArray(value) || JS_GetLength(ctx, value, &count) < 0 || count < 0 || count > AJO_ARTIFACT_ITEM_LIMIT) { artifact_fail("artifact migrations are invalid"); goto done; }
	names = count ? calloc((size_t)count, sizeof(*names)) : NULL; if (count && !names) goto done; name_count = (size_t)count;
	for (index = 0; index < name_count; index++) {
		item = JS_GetPropertyUint32(ctx, value, (uint32_t)index);
		if (artifact_shape(ctx, item, migration_fields, 2) != 1 || artifact_string(ctx, item, "name", &name) <= 0 ||
			artifact_string(ctx, item, "module", &module) <= 0 || !artifact_chunk(artifact, module)) { artifact_fail("artifact migration %zu is invalid or names a missing module", index); goto done; }
		for (prior = 0; prior < index; prior++) if (!strcmp(names[prior], name)) { artifact_fail("duplicate artifact migration '%s'", name); goto done; }
		names[index] = name; name = NULL; free(module); module = NULL; JS_FreeValue(ctx, item); item = JS_UNDEFINED;
	}
	result = 0;
done:
	free(bytes); free(path); free(engine); free(hash); free(name); free(module);
	free(client_root); free(sidecar);
	artifact_strings_free(names, name_count); artifact_strings_free(other_names, other_count);
	JS_FreeValue(ctx, scan_value); JS_FreeValue(ctx, item);
	JS_FreeValue(ctx, value); JS_FreeValue(ctx, root);
	if (result) artifact_free(artifact);
	return result;
}
static JSModuleDef *load_module(JSContext *ctx, const char *name, void *opaque)
{
	AjoArtifact *artifact = opaque;
	AjoArtifactChunk *chunk;
	size_t index;
	size_t length;
	uint8_t *bytes;
	JSValue value;
	JSModuleDef *module;
	if (!strncmp(name, "runtime:", 8) && !artifact_capability(artifact, name)) {
		JS_ThrowReferenceError(ctx, "undeclared capability '%s'", name);
		return NULL;
	}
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
	bytes = artifact_read_verified(artifact, chunk, &length);
	if (!bytes) { JS_ThrowReferenceError(ctx, "artifact module '%s' is missing or fails verification", name); return NULL; }
	value = JS_ReadObject(ctx, bytes, length, JS_READ_OBJ_BYTECODE);
	free(bytes);
	if (JS_IsException(value)) { return NULL; }
	if (!JS_IsModule(value)) { JS_FreeValue(ctx, value);
		JS_ThrowTypeError(ctx, "artifact module '%s' is not a module", name); return NULL; }
	module = JS_VALUE_GET_PTR(value);
	JS_FreeValue(ctx, value);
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
/* The standard console quartet: info/debug join log on stdout, warn joins
 * error on stderr. Unhandled rejections abort the process, so a missing
 * console method in an async path kills the app; the surface apps reasonably
 * call must exist. */
static const JSCFunctionListEntry console_functions[] = {
	JS_CFUNC_MAGIC_DEF("log", 1, console_write, 0), JS_CFUNC_MAGIC_DEF("error", 1, console_write, 1),
	JS_CFUNC_MAGIC_DEF("info", 1, console_write, 0), JS_CFUNC_MAGIC_DEF("debug", 1, console_write, 0),
	JS_CFUNC_MAGIC_DEF("warn", 1, console_write, 1),
};
/* QuickJS exposes lone surrogates to C as WTF-8 (ED A0-BF 80-BF), while
   WHATWG string encoding replaces each with U+FFFD. The encodings have the
   same length, so the fix overwrites each surrogate triple in place. */
void ajo_wtf8_fix_surrogates(uint8_t *bytes, size_t length)
{
	size_t index = 0;
	while (index + 2 < length) {
		if (bytes[index] == 0xED && bytes[index + 1] >= 0xA0 && bytes[index + 1] <= 0xBF &&
			bytes[index + 2] >= 0x80 && bytes[index + 2] <= 0xBF) {
			bytes[index] = 0xEF; bytes[index + 1] = 0xBF; bytes[index + 2] = 0xBD; index += 3;
		} else { index++; }
	}
}
static JSValue ajo_encode_utf8(JSContext *ctx, JSValueConst this_value, int argc,
	JSValueConst *argv)
{
	const char *text; size_t length; uint8_t *buffer; JSValue result; (void)this_value;
	if (argc != 1 || !JS_IsString(argv[0])) {
		return JS_ThrowTypeError(ctx, "encodeUtf8 requires a string");
	}
	text = JS_ToCStringLen(ctx, &length, argv[0]);
	if (!text) { return JS_EXCEPTION; }
	buffer = malloc(length ? length : 1);
	if (!buffer) { JS_FreeCString(ctx, text); return JS_ThrowOutOfMemory(ctx); }
	memcpy(buffer, text, length); JS_FreeCString(ctx, text);
	ajo_wtf8_fix_surrogates(buffer, length);
	result = JS_NewUint8ArrayCopy(ctx, buffer, length); free(buffer); return result;
}
static JSValue ajo_decode_utf8(JSContext *ctx, JSValueConst this_value, int argc,
	JSValueConst *argv)
{
	const uint8_t *bytes; size_t length, index = 0, output = 0, start = 0;
	uint8_t *buffer, needed = 0, lower = 0x80, upper = 0xBF; JSValue result;
	(void)this_value;
	if (argc != 1 || JS_GetTypedArrayType(argv[0]) != JS_TYPED_ARRAY_UINT8) {
		return JS_ThrowTypeError(ctx, "decodeUtf8 requires a Uint8Array");
	}
	bytes = JS_GetUint8Array(ctx, &length, argv[0]);
	if (!bytes && length) { return JS_EXCEPTION; }
	if (length > SIZE_MAX / 3) { return JS_ThrowOutOfMemory(ctx); }
	buffer = malloc(length ? length * 3 : 1);
	if (!buffer) { return JS_ThrowOutOfMemory(ctx); }
	/* WHATWG consumes valid sequences with first-continuation boundaries;
	   an invalid continuation emits one replacement and is reprocessed. */
	while (index < length) {
		uint8_t byte = bytes[index];
		if (!needed) {
			if (byte <= 0x7F) { buffer[output++] = byte; index++; continue; }
			start = index;
			if (byte >= 0xC2 && byte <= 0xDF) { needed = 1; }
			else if (byte >= 0xE0 && byte <= 0xEF) {
				needed = 2;
				if (byte == 0xE0) { lower = 0xA0; }
				else if (byte == 0xED) { upper = 0x9F; }
			} else if (byte >= 0xF0 && byte <= 0xF4) {
				needed = 3;
				if (byte == 0xF0) { lower = 0x90; }
				else if (byte == 0xF4) { upper = 0x8F; }
			} else {
				memcpy(buffer + output, "\xEF\xBF\xBD", 3); output += 3; index++;
				continue;
			}
			index++; continue;
		}
		if (byte < lower || byte > upper) {
			memcpy(buffer + output, "\xEF\xBF\xBD", 3); output += 3;
			needed = 0; lower = 0x80; upper = 0xBF; continue;
		}
		lower = 0x80; upper = 0xBF; index++;
		if (--needed) { continue; }
		memcpy(buffer + output, bytes + start, index - start); output += index - start;
	}
	if (needed) { memcpy(buffer + output, "\xEF\xBF\xBD", 3); output += 3; }
	result = JS_NewStringLen(ctx, (const char *)buffer, output); free(buffer); return result;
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
	AjoRuntimeAuthority authority;
	struct timespec started;
	AjoArtifactChunk *entry_chunk;
	uint8_t *bytes = NULL;
	size_t length;
	int jobs, loop_status, status = 1;
	JSPromiseStateEnum state;
	if (argc < 2) { fprintf(stderr, "usage: ajo <artifact-dir> [args...]\n"); return 1; }
	if (clock_gettime(CLOCK_MONOTONIC, &started) < 0) {
		fprintf(stderr, "[ajo] [error] monotonic clock failed\n"); return 1;
	}
	runtime = JS_NewRuntime();
	ctx = runtime ? JS_NewContextRaw(runtime) : NULL;
	if (!ctx) goto system_error;
	loop = ajo_loop_new(runtime);
	if (!loop) goto loop_error;
	if (ajo_context_add_intrinsics(ctx)) goto exception;
	if (artifact_load(ctx, argv[1], &artifact) < 0) goto done;
	JS_SetModuleLoaderFunc(runtime, NULL, load_module, &artifact);
	ajo_timers_install(loop, ctx);
	if (JS_HasException(ctx)) goto exception;
	authority = (AjoRuntimeAuthority){
		.fs_roots = artifact.fs_roots, .fs_root_count = artifact.fs_root_count,
		.ipc_pipes = artifact.ipc_pipes, .ipc_pipe_count = artifact.ipc_pipe_count,
	};
	if (ajo_app_configure(ctx, argv[1], argv + 2, argc - 2, &authority,
		&started) < 0) goto exception;
	global = JS_GetGlobalObject(ctx); console = JS_NewObject(ctx);
	if (JS_IsException(global) || JS_IsException(console) ||
		JS_SetPropertyFunctionList(ctx, console, console_functions, 5)) goto exception;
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
	bytes = artifact_read_verified(&artifact, entry_chunk, &length);
	if (!bytes) { artifact_fail("artifact entry chunk '%s' is missing or fails verification", artifact.entry); goto done; }
	entry = JS_ReadObject(ctx, bytes, length, JS_READ_OBJ_BYTECODE);
	free(bytes); bytes = NULL;
	if (JS_IsException(entry)) goto exception;
	if (!JS_IsModule(entry)) { JS_ThrowTypeError(ctx, "entry '%s' is not a module", artifact.entry); goto exception; }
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
	free(bytes);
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
