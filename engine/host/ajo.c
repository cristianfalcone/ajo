#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "quickjs.h"
#include "loop.h"
#include "prelude.h"
#include "runtime_modules.h"
AJO_DEFINE_RUNTIME_EXPORTS
typedef struct { const char *name; AjoRuntimeModuleInit *init; const char *const *exports; } RuntimeModule;
#define AJO_RUNTIME_ENTRY(name, init, exports) { name, init, exports },
static const RuntimeModule runtime_modules[] = {
	AJO_RUNTIME_MODULES(AJO_RUNTIME_ENTRY)
};
#undef AJO_RUNTIME_ENTRY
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
static uint8_t *read_file(const char *path, size_t *length)
{
	FILE *file = fopen(path, "rb");
	uint8_t *bytes = NULL;
	long size;
	if (!file || fseek(file, 0, SEEK_END) || (size = ftell(file)) < 0 ||
		fseek(file, 0, SEEK_SET)) goto done;
	bytes = malloc((size_t)size + 1);
	if (!bytes || fread(bytes, 1, (size_t)size, file) != (size_t)size)
		{ free(bytes); bytes = NULL; goto done; }
	bytes[size] = 0; *length = (size_t)size;
done:
	if (file && fclose(file)) { free(bytes); bytes = NULL; }
	return bytes;
}
static char *artifact_path(const char *dir, const char *name, int module)
{
	size_t i, length = strlen(dir) + 2 * strlen(name) + 7;
	char *path = malloc(length), *out;
	if (!path) return NULL;
	out = path + sprintf(path, "%s/", dir);
	for (i = 0; name[i]; i++)
		if (module && name[i] == '/') { *out++ = '_'; *out++ = '_'; } else *out++ = name[i];
	memcpy(out, module ? ".bin" : "", module ? 5 : 1);
	return path;
}
static JSModuleDef *load_module(JSContext *ctx, const char *name, void *opaque)
{
	size_t index;
	char *path;
	size_t length;
	uint8_t *bytes;
	JSValue value;
	JSModuleDef *module;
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
	path = artifact_path(opaque, name, 1);
	if (!path) return JS_ThrowOutOfMemory(ctx), NULL;
	bytes = read_file(path, &length);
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
int main(int argc, char **argv)
{
	JSRuntime *runtime = NULL;
	JSContext *ctx = NULL, *job_ctx;
	AjoLoop *loop = NULL;
	JSValue global = JS_UNDEFINED, console = JS_UNDEFINED, entry = JS_UNDEFINED;
	JSValue result = JS_UNDEFINED;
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
	ajo_timers_install(loop, ctx);
	if (JS_HasException(ctx)) goto exception;
	if (ajo_app_configure(ctx, argv[1], argv + 2, argc - 2) < 0) goto exception;
	global = JS_GetGlobalObject(ctx); console = JS_NewObject(ctx);
	if (JS_IsException(global) || JS_IsException(console) ||
		JS_SetPropertyFunctionList(ctx, console, console_functions, 2)) goto exception;
	jobs = JS_SetPropertyStr(ctx, global, "console", console);
	console = JS_UNDEFINED; /* JS_SetPropertyStr consumes console. */
	if (jobs < 0) goto exception;
	if (ajo_run_prelude(runtime, ctx) < 0) { goto done; }
	JS_SetModuleLoaderFunc(runtime, NULL, load_module, argv[1]);
	path = artifact_path(argv[1], "entry.txt", 0); bytes = path ? read_file(path, &length) : NULL;
	if (!bytes || length < 5 || memcmp(bytes + length - 5, ".bin\n", 5) ||
		memchr(bytes, '\0', length) || memchr(bytes, '\n', length - 1))
		goto artifact_error;
	bytes[--length] = '\0';
	if (strchr((char *)bytes, '/')) goto artifact_error;
	free(path); path = artifact_path(argv[1], (char *)bytes, 0);
	free(bytes); bytes = path ? read_file(path, &length) : NULL;
	if (!bytes) goto artifact_error;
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
artifact_error:
	fprintf(stderr, "[ajo] [error] invalid artifact file %s\n", path ? path : argv[1]); goto done;
system_error:
	fprintf(stderr, "[ajo] [error] out of memory\n"); goto done;
loop_error:
	fprintf(stderr, "[ajo] [error] event loop failure\n"); goto done;
exception:
	dump_exception(ctx);
done:
	free(bytes); free(path);
	if (ctx) ajo_app_cleanup(ctx);
	ajo_loop_free(loop);
	if (ctx) {
		JS_FreeValue(ctx, result); JS_FreeValue(ctx, entry);
		JS_FreeValue(ctx, console); JS_FreeValue(ctx, global);
		JS_FreeContext(ctx);
	}
	if (runtime) JS_FreeRuntime(runtime);
	return status;
}
