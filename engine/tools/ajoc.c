#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include "quickjs.h"
#include "quickjs-libc.h"
#include "../host/runtime_modules.h"
AJO_DEFINE_RUNTIME_EXPORTS
typedef struct { char *name, *path; JSModuleDef *module; } Module;
typedef struct { Module *items; size_t length; } Modules;
static int runtime_stub_init(JSContext *ctx, JSModuleDef *module)
{
	(void)ctx; (void)module;
	return 0;
}
static int runtime_stub_exports(JSContext *ctx, JSModuleDef *module,
	const char *const *exports)
{
	for (; *exports; exports++) {
		if (JS_AddModuleExport(ctx, module, *exports) < 0) { return -1; }
	}
	return 0;
}
static JSModuleDef *runtime_stub(JSContext *ctx, const char *name)
{
	JSModuleDef *module;
#define AJO_RUNTIME_STUB(module_name, init, exports) \
	if (!strcmp(name, module_name)) { \
		module = JS_NewCModule(ctx, module_name, runtime_stub_init); \
		return !module || runtime_stub_exports(ctx, module, exports) < 0 ? \
			NULL : module; \
	}
	AJO_RUNTIME_MODULES(AJO_RUNTIME_STUB)
#undef AJO_RUNTIME_STUB
	JS_ThrowReferenceError(ctx, "unknown runtime module '%s'", name);
	return NULL;
}
static void dump_exception(JSContext *ctx, const char *path)
{
	JSValue exception = JS_GetException(ctx);
	const char *text = JS_ToCString(ctx, exception);
	fprintf(stderr, "[ajo] [error] %s: %s\n", path,
		text ? text : "JavaScript exception");
	JS_FreeCString(ctx, text); JS_FreeValue(ctx, exception);
}
static JSModuleDef *record_module(JSContext *ctx, const char *name, void *opaque,
	JSValueConst attributes)
{
	Modules *modules = opaque;
	JSModuleDef *module;
	Module *items;
	if (!strncmp(name, "runtime:", 8)) return runtime_stub(ctx, name);
	module = js_module_loader(ctx, name, NULL, attributes);
	if (!module) return NULL;
	items = js_realloc(ctx, modules->items,
		(modules->length + 1) * sizeof(*items));
	if (!items) return NULL;
	modules->items = items;
	items[modules->length].name = js_strdup(ctx, name);
	if (!items[modules->length].name) return NULL;
	items[modules->length].path = NULL;
	items[modules->length++].module = module;
	return module;
}
static char *module_path(JSContext *ctx, const char *dir, const char *name)
{
	size_t i, length = strlen(dir) + 2 * strlen(name) + 7;
	char *path = js_malloc(ctx, length), *out;
	if (!path) return NULL;
	out = path + sprintf(path, "%s/", dir);
	for (i = 0; name[i]; i++) {
		if (name[i] == '/') { *out++ = '_'; *out++ = '_'; }
		else *out++ = name[i];
	}
	memcpy(out, ".bin", 5);
	return path;
}
static int write_module(JSContext *ctx, const char *path, JSValueConst module)
{
	size_t length;
	uint8_t *bytes = JS_WriteObject(ctx, &length, module, JS_WRITE_OBJ_BYTECODE);
	FILE *file = bytes ? fopen(path, "wb") : NULL;
	int failed = !bytes || !file;
	if (!failed && fwrite(bytes, 1, length, file) != length) failed = 1;
	if (file && fclose(file)) failed = 1;
	js_free(ctx, bytes);
	if (!failed)
		return 0;
	fprintf(stderr, "[ajo] [error] cannot write %s\n", path);
	unlink(path);
	return -1;
}
int main(int argc, char **argv)
{
	JSRuntime *runtime = NULL;
	JSContext *ctx = NULL;
	JSValue entry = JS_UNDEFINED;
	Modules modules = {0};
	uint8_t *source = NULL;
	size_t length, i;
	char *temp = NULL, *entry_path = NULL, *index_path = NULL;
	FILE *index = NULL;
	int failed, status = 1, created = 0;
	if (argc != 3) { fprintf(stderr, "usage: ajoc <entry.js> <outdir>\n"); return 1; }
	temp = malloc(strlen(argv[2]) + 32);
	if (!temp) { fprintf(stderr, "[ajo] [error] out of memory\n"); goto done; }
	sprintf(temp, "%s.tmp.%ld", argv[2], (long)getpid());
	if (mkdir(temp, 0700)) {
		fprintf(stderr, "[ajo] [error] cannot create %s: %s\n", temp, strerror(errno));
		goto done;
	}
	created = 1;
	runtime = JS_NewRuntime();
	ctx = runtime ? JS_NewContext(runtime) : NULL;
	if (!ctx) { fprintf(stderr, "[ajo] [error] cannot create compiler context\n"); goto done; }
	JS_SetModuleLoaderFunc2(runtime, NULL, record_module,
		js_module_check_attributes, &modules);
	source = js_load_file(ctx, &length, argv[1]);
	if (!source) { fprintf(stderr, "[ajo] [error] cannot read %s\n", argv[1]); goto done; }
	entry = JS_Eval(ctx, (char *)source, length, argv[1],
		JS_EVAL_TYPE_MODULE | JS_EVAL_FLAG_COMPILE_ONLY);
	js_free(ctx, source);
	source = NULL;
	if (JS_IsException(entry) || JS_ResolveModule(ctx, entry) < 0) {
		dump_exception(ctx, argv[1]);
		goto done;
	}
	entry_path = module_path(ctx, temp, argv[1]);
	if (!entry_path || write_module(ctx, entry_path, entry))
		goto done;
	for (i = 0; i < modules.length; i++) {
		modules.items[i].path = module_path(ctx, temp, modules.items[i].name);
		if (!modules.items[i].path || write_module(ctx, modules.items[i].path,
			JS_MKPTR(JS_TAG_MODULE, modules.items[i].module)))
			goto done;
	}
	index_path = js_malloc(ctx, strlen(temp) + 11);
	if (!index_path)
		goto done;
	sprintf(index_path, "%s/entry.txt", temp);
	index = fopen(index_path, "wb");
	failed = !index;
	if (!failed && fprintf(index, "%s\n", strrchr(entry_path, '/') + 1) < 0)
		failed = 1;
	if (index && fclose(index)) failed = 1;
	index = NULL;
	if (failed) {
		fprintf(stderr, "[ajo] [error] cannot write %s\n", index_path);
		goto done;
	}
	if (rename(temp, argv[2])) {
		fprintf(stderr, "[ajo] [error] cannot publish %s: %s\n", argv[2], strerror(errno));
		goto done;
	}
	created = 0;
	status = 0;
done:
	if (index) fclose(index);
	if (created) {
		if (entry_path) unlink(entry_path);
		if (index_path) unlink(index_path);
		for (i = 0; i < modules.length; i++)
			if (modules.items[i].path) unlink(modules.items[i].path);
		rmdir(temp);
	}
	if (ctx) {
		js_free(ctx, source); js_free(ctx, entry_path); js_free(ctx, index_path);
		JS_FreeValue(ctx, entry);
		for (i = 0; i < modules.length; i++) {
			js_free(ctx, modules.items[i].name);
			js_free(ctx, modules.items[i].path);
		}
		js_free(ctx, modules.items);
		JS_FreeContext(ctx);
	}
	if (runtime) JS_FreeRuntime(runtime);
	free(temp);
	return status;
}
