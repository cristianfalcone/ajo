#define _GNU_SOURCE 1
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include "quickjs.h"
#include "quickjs-libc.h"
#include "../host/context.h"
#include "../host/sha256.h"
#include "test262-artifact.h"

typedef struct {
	uint32_t kind;
	char *name;
	const uint8_t *bytes;
	size_t length;
	JSModuleDef *module;
} AjoTest262Unit;

typedef struct {
	uint8_t *bytes;
	size_t length;
	uint32_t mode;
	uint32_t phase;
	uint32_t asynchronous;
	char *path;
	char *type;
	char *pin;
	AjoTest262Unit *units;
	size_t unit_count;
} AjoTest262Artifact;

typedef struct {
	const uint8_t *next;
	const uint8_t *end;
	int failed;
} AjoTest262Reader;

typedef struct {
	AjoTest262Artifact *artifact;
	int asynchronous_done;
	char *asynchronous_error;
} AjoTest262Run;

static uint32_t ajo_reader_u32(AjoTest262Reader *reader)
{
	uint32_t value;
	if (reader->failed || (size_t)(reader->end - reader->next) < 4) {
		reader->failed = 1;
		return 0;
	}
	value = (uint32_t)reader->next[0] |
		(uint32_t)reader->next[1] << 8 |
		(uint32_t)reader->next[2] << 16 |
		(uint32_t)reader->next[3] << 24;
	reader->next += 4;
	return value;
}

static const uint8_t *ajo_reader_bytes(AjoTest262Reader *reader, size_t length)
{
	const uint8_t *bytes;
	if (reader->failed || length > (size_t)(reader->end - reader->next)) {
		reader->failed = 1;
		return NULL;
	}
	bytes = reader->next;
	reader->next += length;
	return bytes;
}

static char *ajo_reader_string(AjoTest262Reader *reader)
{
	uint32_t length = ajo_reader_u32(reader);
	const uint8_t *bytes;
	char *text;
	if (length > AJO_TEST262_STRING_LIMIT ||
		!(bytes = ajo_reader_bytes(reader, length)) || memchr(bytes, 0, length)) {
		reader->failed = 1;
		return NULL;
	}
	text = malloc((size_t)length + 1);
	if (!text) { reader->failed = 1; return NULL; }
	memcpy(text, bytes, length);
	text[length] = 0;
	return text;
}

static int ajo_hex(const char *text, size_t length)
{
	size_t index;
	for (index = 0; index < length; index++)
		if (!((text[index] >= '0' && text[index] <= '9') ||
			(text[index] >= 'a' && text[index] <= 'f'))) return 0;
	return 1;
}

static int ajo_safe_relative(const char *path)
{
	const char *segment = path, *end;
	size_t length;
	if (!*path || *path == '/' || strchr(path, '\\')) return 0;
	for (;;) {
		end = strchr(segment, '/');
		length = end ? (size_t)(end - segment) : strlen(segment);
		if (!length || (length == 1 && segment[0] == '.') ||
			(length == 2 && segment[0] == '.' && segment[1] == '.')) return 0;
		if (!end) return 1;
		segment = end + 1;
	}
}

static void ajo_artifact_free(AjoTest262Artifact *artifact)
{
	size_t index;
	for (index = 0; index < artifact->unit_count; index++)
		free(artifact->units[index].name);
	free(artifact->units);
	free(artifact->path);
	free(artifact->type);
	free(artifact->pin);
	free(artifact->bytes);
	memset(artifact, 0, sizeof(*artifact));
}

static int ajo_artifact_load(const char *path, AjoTest262Artifact *artifact)
{
	AjoTest262Reader reader = {0};
	FILE *file = fopen(path, "rb");
	struct stat info;
	const char *name = strrchr(path, '/');
	char hash[65];
	const uint8_t *magic;
	uint32_t version;
	size_t index, other;
	int result = -1;
	name = name ? name + 1 : path;
	if (!file || fstat(fileno(file), &info) || !S_ISREG(info.st_mode) ||
		info.st_size <= 0 || (uint64_t)info.st_size > AJO_TEST262_ARTIFACT_LIMIT) {
		fprintf(stderr, "[ajo] [error] invalid test262 artifact %s\n", path);
		goto done;
	}
	artifact->length = (size_t)info.st_size;
	artifact->bytes = malloc(artifact->length);
	if (!artifact->bytes || fread(artifact->bytes, 1, artifact->length, file) !=
		artifact->length) goto done;
	ajo_sha256_hex(artifact->bytes, artifact->length, hash);
	if (strlen(name) != 69 || strcmp(name + 64, ".t262") ||
		!ajo_hex(name, 64) || strncmp(name, hash, 64)) {
		fprintf(stderr, "[ajo] [error] test262 artifact address mismatch: %s\n", path);
		goto done;
	}
	reader.next = artifact->bytes;
	reader.end = artifact->bytes + artifact->length;
	magic = ajo_reader_bytes(&reader, AJO_TEST262_ARTIFACT_MAGIC_SIZE);
	if (!magic || memcmp(magic, AJO_TEST262_ARTIFACT_MAGIC,
		AJO_TEST262_ARTIFACT_MAGIC_SIZE))
		reader.failed = 1;
	version = ajo_reader_u32(&reader);
	artifact->mode = ajo_reader_u32(&reader);
	artifact->phase = ajo_reader_u32(&reader);
	artifact->asynchronous = ajo_reader_u32(&reader);
	artifact->unit_count = ajo_reader_u32(&reader);
	artifact->path = ajo_reader_string(&reader);
	artifact->type = ajo_reader_string(&reader);
	artifact->pin = ajo_reader_string(&reader);
	if (version != AJO_TEST262_ARTIFACT_VERSION ||
		(artifact->mode != AJO_TEST262_MODE_STRICT &&
		 artifact->mode != AJO_TEST262_MODE_MODULE) ||
		(artifact->phase != AJO_TEST262_PHASE_POSITIVE &&
		 artifact->phase != AJO_TEST262_PHASE_RUNTIME) ||
		artifact->asynchronous > 1 || !artifact->unit_count ||
		artifact->unit_count > AJO_TEST262_ITEM_LIMIT || !artifact->path ||
		!artifact->type || !artifact->pin || !ajo_safe_relative(artifact->path) ||
		strlen(artifact->pin) != 40 || !ajo_hex(artifact->pin, 40) ||
		(artifact->phase == AJO_TEST262_PHASE_POSITIVE ?
		 strcmp(artifact->type, "-") : !strcmp(artifact->type, "-")))
		reader.failed = 1;
	artifact->units = calloc(artifact->unit_count, sizeof(*artifact->units));
	if (!artifact->units) reader.failed = 1;
	for (index = 0; index < artifact->unit_count && !reader.failed; index++) {
		AjoTest262Unit *unit = &artifact->units[index];
		unit->kind = ajo_reader_u32(&reader);
		unit->name = ajo_reader_string(&reader);
		unit->length = ajo_reader_u32(&reader);
		unit->bytes = ajo_reader_bytes(&reader, unit->length);
		if ((unit->kind != AJO_TEST262_UNIT_HARNESS &&
			unit->kind != AJO_TEST262_UNIT_SCRIPT &&
			unit->kind != AJO_TEST262_UNIT_MODULE) || !unit->name ||
			!ajo_safe_relative(unit->name) || !unit->length) reader.failed = 1;
		for (other = 0; other < index; other++)
			if (!strcmp(artifact->units[other].name, unit->name)) reader.failed = 1;
	}
	if (reader.next != reader.end) reader.failed = 1;
	if (reader.failed) {
		fprintf(stderr, "[ajo] [error] malformed test262 artifact %s\n", path);
		goto done;
	}
	result = 0;
done:
	if (file && fclose(file) && !result) result = -1;
	if (result) ajo_artifact_free(artifact);
	return result;
}

static void ajo_dump_exception(JSContext *ctx)
{
	/* Consumes and reports the context's pending exception. */
	JSValue exception = JS_GetException(ctx), stack = JS_UNDEFINED;
	const char *text = JS_ToCString(ctx, exception), *trace = NULL;
	fprintf(stderr, "[ajo] [error] %s\n", text ? text : "JavaScript exception");
	if (JS_IsObject(exception)) {
		stack = JS_GetPropertyStr(ctx, exception, "stack");
		if (!JS_IsException(stack) && !JS_IsUndefined(stack))
			trace = JS_ToCString(ctx, stack);
		if (trace) fprintf(stderr, "%s\n", trace);
	}
	JS_FreeCString(ctx, trace);
	JS_FreeCString(ctx, text);
	JS_FreeValue(ctx, stack);
	JS_FreeValue(ctx, exception);
}

static int ajo_exception_matches(JSContext *ctx, const char *expected)
{
	/* Consumes the pending runtime exception. */
	JSValue exception = JS_GetException(ctx), name = JS_UNDEFINED;
	const char *text = NULL;
	int matches = 0;
	if (JS_IsObject(exception)) {
		name = JS_GetPropertyStr(ctx, exception, "name");
		if (!JS_IsException(name)) text = JS_ToCString(ctx, name);
	}
	if (text && !strcmp(text, expected)) matches = 1;
	if (!matches) {
		const char *exception_text = JS_ToCString(ctx, exception);
		fprintf(stderr, "[ajo] [error] expected %s, got %s\n", expected,
			exception_text ? exception_text : "JavaScript exception");
		JS_FreeCString(ctx, exception_text);
	}
	JS_FreeCString(ctx, text);
	JS_FreeValue(ctx, name);
	JS_FreeValue(ctx, exception);
	return matches;
}

static JSValue ajo_print(JSContext *ctx, JSValueConst this_value, int argc,
	JSValueConst *argv)
{
	AjoTest262Run *run = JS_GetContextOpaque(ctx);
	const char *text;
	int index;
	(void)this_value;
	for (index = 0; index < argc; index++) {
		text = JS_ToCString(ctx, argv[index]);
		if (!text) return JS_EXCEPTION;
		if (!strcmp(text, "Test262:AsyncTestComplete"))
			run->asynchronous_done++;
		else if (!strncmp(text, "Test262:AsyncTestFailure", 24)) {
			char *copy = strdup(text);
			if (!copy) {
				JS_FreeCString(ctx, text);
				return JS_ThrowOutOfMemory(ctx);
			}
			free(run->asynchronous_error);
			run->asynchronous_error = copy;
			run->asynchronous_done = -1;
		}
		JS_FreeCString(ctx, text);
	}
	return JS_UNDEFINED;
}

static JSValue ajo_detach_array_buffer(JSContext *ctx,
	JSValueConst this_value, int argc, JSValueConst *argv)
{
	(void)this_value;
	if (argc != 1) return JS_ThrowTypeError(ctx, "detachArrayBuffer requires one argument");
	JS_DetachArrayBuffer(ctx, argv[0]);
	return JS_UNDEFINED;
}

static int ajo_helpers(JSContext *ctx)
{
	JSValue global = JS_GetGlobalObject(ctx), object = JS_UNDEFINED;
	int failed = JS_IsException(global), status;
	if (!failed && JS_SetPropertyStr(ctx, global, "print",
		JS_NewCFunction(ctx, ajo_print, "print", 1)) < 0) failed = 1;
	if (!failed) object = JS_NewObject(ctx);
	if (!failed && (JS_IsException(object) ||
		JS_SetPropertyStr(ctx, object, "detachArrayBuffer",
			JS_NewCFunction(ctx, ajo_detach_array_buffer,
				"detachArrayBuffer", 1)) < 0 ||
		JS_SetPropertyStr(ctx, object, "codePointRange",
			JS_NewCFunction(ctx, js_string_codePointRange,
				"codePointRange", 2)) < 0 ||
		JS_SetPropertyStr(ctx, object, "global", JS_DupValue(ctx, global)) < 0))
		failed = 1;
	if (!failed) {
		status = JS_SetPropertyStr(ctx, global, "$262", object);
		object = JS_UNDEFINED; /* JS_SetPropertyStr consumes the object. */
		if (status < 0) failed = 1;
	}
	JS_FreeValue(ctx, object);
	JS_FreeValue(ctx, global);
	return failed ? -1 : 0;
}

static AjoTest262Unit *ajo_unit(AjoTest262Artifact *artifact,
	const char *name, uint32_t kind)
{
	size_t index;
	for (index = 0; index < artifact->unit_count; index++)
		if (artifact->units[index].kind == kind &&
			!strcmp(artifact->units[index].name, name)) return &artifact->units[index];
	return NULL;
}

static JSModuleDef *ajo_module_loader(JSContext *ctx, const char *name,
	void *opaque)
{
	/* The context owns deserialized modules; units cache borrowed pointers. */
	AjoTest262Artifact *artifact = opaque;
	AjoTest262Unit *unit = ajo_unit(artifact, name, AJO_TEST262_UNIT_MODULE);
	JSValue value;
	if (!unit) {
		JS_ThrowReferenceError(ctx, "compiled test has no module '%s'", name);
		return NULL;
	}
	if (unit->module) return unit->module;
	value = JS_ReadObject(ctx, unit->bytes, unit->length, JS_READ_OBJ_BYTECODE);
	if (JS_IsException(value)) return NULL;
	if (!JS_IsModule(value)) {
		JS_FreeValue(ctx, value);
		JS_ThrowTypeError(ctx, "compiled unit '%s' is not a module", name);
		return NULL;
	}
	unit->module = JS_VALUE_GET_PTR(value);
	JS_FreeValue(ctx, value);
	return unit->module;
}

static int ajo_run_harness(JSContext *ctx, AjoTest262Artifact *artifact)
{
	size_t index;
	for (index = 0; index < artifact->unit_count; index++) {
		AjoTest262Unit *unit = &artifact->units[index];
		JSValue value;
		if (unit->kind != AJO_TEST262_UNIT_HARNESS) continue;
		value = JS_ReadObject(ctx, unit->bytes, unit->length, JS_READ_OBJ_BYTECODE);
		if (JS_IsException(value)) return -1;
		if (JS_IsModule(value)) {
			JS_FreeValue(ctx, value);
			return -1;
		}
		value = JS_EvalFunction(ctx, value); /* Consumes the bytecode value. */
		if (JS_IsException(value)) return -1;
		JS_FreeValue(ctx, value);
	}
	return 0;
}

static int ajo_finish(AjoTest262Run *run, JSRuntime *runtime, JSContext *ctx,
	JSValue result, int module, int threw)
{
	/* Borrows result; the caller frees it after completion checks. */
	JSContext *job_ctx = ctx;
	JSPromiseStateEnum state;
	int jobs, failed = threw;
	while (!failed && (jobs = JS_ExecutePendingJob(runtime, &job_ctx)) > 0) {}
	if (!failed && jobs < 0) {
		ctx = job_ctx;
		failed = 1;
	}
	if (!failed && module) {
		state = JS_PromiseState(ctx, result);
		if (state == JS_PROMISE_REJECTED) {
			JS_Throw(ctx, JS_PromiseResult(ctx, result));
			failed = 1;
		} else if (state != JS_PROMISE_FULFILLED) {
			fprintf(stderr, "[ajo] [error] module promise is pending\n");
			return 1;
		}
	}
	if (failed) {
		if (run->artifact->phase == AJO_TEST262_PHASE_RUNTIME)
			return ajo_exception_matches(ctx, run->artifact->type) ? 0 : 1;
		ajo_dump_exception(ctx);
		return 1;
	}
	if (run->artifact->phase == AJO_TEST262_PHASE_RUNTIME) {
		fprintf(stderr, "[ajo] [error] expected runtime %s but test completed\n",
			run->artifact->type);
		return 1;
	}
	if (run->artifact->asynchronous && run->asynchronous_done != 1) {
		fprintf(stderr, "[ajo] [error] $DONE count is %d, expected 1\n",
			run->asynchronous_done);
		if (run->asynchronous_error)
			fprintf(stderr, "[ajo] [error] %s\n", run->asynchronous_error);
		return 1;
	}
	return 0;
}

static int ajo_execute(AjoTest262Artifact *artifact)
{
	JSRuntime *runtime = NULL;
	JSContext *ctx = NULL;
	AjoTest262Unit *entry;
	AjoTest262Run run = {.artifact = artifact};
	JSValue value = JS_UNDEFINED, result = JS_UNDEFINED;
	int module = artifact->mode == AJO_TEST262_MODE_MODULE;
	int status = 2, threw = 0;
	runtime = JS_NewRuntime();
	ctx = runtime ? JS_NewContextRaw(runtime) : NULL;
	if (!ctx || ajo_context_add_intrinsics(ctx)) goto done;
	JS_SetContextOpaque(ctx, &run);
	JS_SetModuleLoaderFunc(runtime, NULL, ajo_module_loader, artifact);
	if (ajo_helpers(ctx) || ajo_run_harness(ctx, artifact)) {
		fprintf(stderr, "[ajo] [error] test262 harness failed for %s\n", artifact->path);
		if (JS_HasException(ctx)) ajo_dump_exception(ctx);
		goto done;
	}
	entry = ajo_unit(artifact, artifact->path,
		module ? AJO_TEST262_UNIT_MODULE : AJO_TEST262_UNIT_SCRIPT);
	if (!entry) {
		fprintf(stderr, "[ajo] [error] test262 artifact has no entry %s\n",
			artifact->path);
		goto done;
	}
	value = JS_ReadObject(ctx, entry->bytes, entry->length, JS_READ_OBJ_BYTECODE);
	if (JS_IsException(value)) goto infrastructure_exception;
	if (module) {
		if (!JS_IsModule(value)) goto infrastructure_exception;
		if (JS_ResolveModule(ctx, value) < 0) {
			ajo_dump_exception(ctx);
			status = 1;
			printf("FAIL\t%s\tmodule\n", artifact->path);
			goto done;
		}
	} else if (JS_IsModule(value)) goto done;
	result = JS_EvalFunction(ctx, value); /* Consumes the bytecode value. */
	value = JS_UNDEFINED;
	threw = JS_IsException(result);
	status = ajo_finish(&run, runtime, ctx, result, module, threw);
	printf("%s\t%s\t%s\n", status ? "FAIL" : "PASS", artifact->path,
		module ? "module" : "strict");
	goto done;
infrastructure_exception:
	fprintf(stderr, "[ajo] [error] cannot load compiled execution %s\n",
		artifact->path);
	if (JS_HasException(ctx)) ajo_dump_exception(ctx);
done:
	free(run.asynchronous_error);
	if (ctx) {
		JS_FreeValue(ctx, result);
		JS_FreeValue(ctx, value);
		JS_FreeContext(ctx);
	}
	if (runtime) JS_FreeRuntime(runtime);
	return status;
}

int main(int argc, char **argv)
{
	AjoTest262Artifact artifact = {0};
	int status;
	if (argc == 2 && !strcmp(argv[1], "--self-crash")) {
		raise(SIGSEGV);
		return 2;
	}
	if (argc != 2) {
		fprintf(stderr, "usage: ajo-test262-run <content-addressed-artifact>\n");
		return 2;
	}
	if (ajo_artifact_load(argv[1], &artifact)) return 2;
	status = ajo_execute(&artifact);
	ajo_artifact_free(&artifact);
	return status;
}
