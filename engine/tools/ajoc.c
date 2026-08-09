#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include "quickjs.h"
#include "quickjs-libc.h"
#include "../host/artifact.h"
#include "../host/sha256.h"
#include "../host/runtime_modules.h"
AJO_DEFINE_RUNTIME_EXPORTS
typedef struct { char *name, *path, hash[65]; JSModuleDef *module; } Module;
typedef struct { Module *items; size_t length; char **capabilities; size_t capability_count; } Modules;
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
static int record_capability(JSContext *ctx, Modules *modules, const char *name)
{
	char **items;
	size_t index;
	for (index = 0; index < modules->capability_count; index++)
		if (!strcmp(modules->capabilities[index], name)) return 0;
	items = js_realloc(ctx, modules->capabilities,
		(modules->capability_count + 1) * sizeof(*items));
	if (!items) return -1;
	modules->capabilities = items;
	items[modules->capability_count] = js_strdup(ctx, name);
	if (!items[modules->capability_count]) return -1;
	modules->capability_count++;
	return 0;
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
	if (!strncmp(name, "runtime:", 8)) {
		module = runtime_stub(ctx, name);
		return !module || record_capability(ctx, modules, name) < 0 ? NULL : module;
	}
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
static char *module_path(JSContext *ctx, const char *dir, size_t index)
{
	size_t length = strlen(dir) + 32;
	char *path = js_malloc(ctx, length);
	if (!path) return NULL;
	snprintf(path, length, "%s/chunk-%zu.bin", dir, index);
	return path;
}
static int write_module(JSContext *ctx, const char *path, JSValueConst module,
	char hash[65])
{
	size_t length;
	uint8_t *bytes = JS_WriteObject(ctx, &length, module, JS_WRITE_OBJ_BYTECODE);
	FILE *file = bytes ? fopen(path, "wb") : NULL;
	int failed = !bytes || !file;
	if (bytes) ajo_sha256_hex(bytes, length, hash);
	if (!failed && fwrite(bytes, 1, length, file) != length) failed = 1;
	if (file && fclose(file)) failed = 1;
	js_free(ctx, bytes);
	if (!failed)
		return 0;
	fprintf(stderr, "[ajo] [error] cannot write %s\n", path);
	unlink(path);
	return -1;
}
static int json_string(FILE *file, const char *text)
{
	const unsigned char *byte = (const unsigned char *)text;
	if (fputc('"', file) == EOF) return -1;
	for (; *byte; byte++) {
		if (*byte == '"' || *byte == '\\') {
			if (fputc('\\', file) == EOF || fputc(*byte, file) == EOF) return -1;
		} else if (*byte < 0x20) {
			if (fprintf(file, "\\u%04x", *byte) < 0) return -1;
		} else if (fputc(*byte, file) == EOF) return -1;
	}
	return fputc('"', file) == EOF ? -1 : 0;
}
static int compare_string(const void *left, const void *right)
{
	return strcmp(*(const char *const *)left, *(const char *const *)right);
}
static int write_manifest(const char *path, const char *entry,
	const char *entry_path, const char entry_hash[65], Modules *modules)
{
	FILE *file = fopen(path, "wb");
	size_t index;
	int failed = !file;
#define PUT(text) do { if (!failed && fputs(text, file) == EOF) failed = 1; } while (0)
#define STRING(text) do { if (!failed && json_string(file, text) < 0) failed = 1; } while (0)
	PUT("{\n\t\"schema\": 1,\n\t\"engine\": \""); PUT(AJO_ENGINE_PIN);
	PUT("\",\n\t\"entry\": "); STRING(entry); PUT(",\n\t\"chunks\": [\n");
	PUT("\t\t{ \"name\": "); STRING(entry); PUT(", \"file\": ");
	STRING(strrchr(entry_path, '/') + 1); PUT(", \"sha256\": \""); PUT(entry_hash); PUT("\" }");
	for (index = 0; index < modules->length; index++) {
		PUT(",\n\t\t{ \"name\": "); STRING(modules->items[index].name); PUT(", \"file\": ");
		STRING(strrchr(modules->items[index].path, '/') + 1); PUT(", \"sha256\": \"");
		PUT(modules->items[index].hash); PUT("\" }");
	}
	PUT("\n\t],\n\t\"capabilities\": [");
	for (index = 0; index < modules->capability_count; index++) {
		PUT(index ? ", " : " "); STRING(modules->capabilities[index]);
	}
	PUT(modules->capability_count ? " ]\n}\n" : "]\n}\n");
	if (file && fclose(file)) failed = 1;
#undef STRING
#undef PUT
	if (!failed) return 0;
	fprintf(stderr, "[ajo] [error] cannot write %s\n", path); unlink(path);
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
	char *temp = NULL, *entry_path = NULL, *manifest_path = NULL;
	char entry_hash[65];
	int status = 1, created = 0;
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
	entry_path = module_path(ctx, temp, 0);
	if (!entry_path || write_module(ctx, entry_path, entry, entry_hash))
		goto done;
	for (i = 0; i < modules.length; i++) {
		modules.items[i].path = module_path(ctx, temp, i + 1);
		if (!modules.items[i].path || write_module(ctx, modules.items[i].path,
			JS_MKPTR(JS_TAG_MODULE, modules.items[i].module), modules.items[i].hash))
			goto done;
	}
	if (modules.capability_count > 1)
		qsort(modules.capabilities, modules.capability_count,
			sizeof(*modules.capabilities), compare_string);
	manifest_path = js_malloc(ctx, strlen(temp) + 15);
	if (!manifest_path)
		goto done;
	sprintf(manifest_path, "%s/manifest.json", temp);
	if (write_manifest(manifest_path, argv[1], entry_path, entry_hash, &modules)) goto done;
	if (rename(temp, argv[2])) {
		fprintf(stderr, "[ajo] [error] cannot publish %s: %s\n", argv[2], strerror(errno));
		goto done;
	}
	created = 0;
	status = 0;
done:
	if (created) {
		if (entry_path) unlink(entry_path);
		if (manifest_path) unlink(manifest_path);
		for (i = 0; i < modules.length; i++)
			if (modules.items[i].path) unlink(modules.items[i].path);
		rmdir(temp);
	}
	if (ctx) {
		js_free(ctx, source); js_free(ctx, entry_path); js_free(ctx, manifest_path);
		JS_FreeValue(ctx, entry);
		for (i = 0; i < modules.length; i++) {
			js_free(ctx, modules.items[i].name);
			js_free(ctx, modules.items[i].path);
		}
		for (i = 0; i < modules.capability_count; i++)
			js_free(ctx, modules.capabilities[i]);
		js_free(ctx, modules.capabilities);
		js_free(ctx, modules.items);
		JS_FreeContext(ctx);
	}
	if (runtime) JS_FreeRuntime(runtime);
	free(temp);
	return status;
}
