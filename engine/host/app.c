#define _GNU_SOURCE 1
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include "loop.h"
#include "runtime_modules.h"

typedef struct {
	JSContext *ctx; AjoLoop *loop; char *root, *data; char **argv; int argc, fired, registered;
	JSValue *callbacks; size_t callback_count;
} AjoApp; /* Owns root, data, and every callback value; argv is borrowed from main. */

static AjoApp *ajo_app_state(JSContext *ctx) { return JS_GetRuntimeOpaque(JS_GetRuntime(ctx)); }
static int ajo_app_put(JSContext *ctx, JSValueConst object, const char *name, JSValue *value) {
	int result = JS_DefinePropertyValueStr(ctx, object, name, *value, JS_PROP_ENUMERABLE); *value = JS_UNDEFINED; return result; }

static JSValue ajo_app_env(JSContext *ctx, JSValueConst this_value, int argc, JSValueConst *argv) {
	const char *name, *value; JSValue result; (void)this_value;
	if (argc != 1 || !JS_IsString(argv[0])) { return JS_ThrowTypeError(ctx, "environment name must be a string"); }
	name = JS_ToCString(ctx, argv[0]); if (!name) { return JS_EXCEPTION; }
	value = getenv(name); result = value ? JS_NewString(ctx, value) : JS_UNDEFINED; JS_FreeCString(ctx, name); return result; }

static JSValue ajo_app_on_shutdown(JSContext *ctx, JSValueConst this_value, int argc, JSValueConst *argv) {
	AjoApp *app = ajo_app_state(ctx); JSValue *callbacks; (void)this_value;
	if (argc != 1 || !JS_IsFunction(ctx, argv[0])) { return JS_ThrowTypeError(ctx, "shutdown callback must be callable"); }
	if (!app || app->fired) { return JS_UNDEFINED; }
	if (app->callback_count == SIZE_MAX / sizeof(*callbacks)) { return JS_ThrowOutOfMemory(ctx); }
	callbacks = realloc(app->callbacks, (app->callback_count + 1) * sizeof(*callbacks));
	if (!callbacks) { return JS_ThrowOutOfMemory(ctx); }
	app->callbacks = callbacks; callbacks[app->callback_count++] = JS_DupValue(ctx, argv[0]); return JS_UNDEFINED; }

static void ajo_app_shutdown(void *opaque) {
	AjoApp *app = opaque; size_t index, length = app->callback_count; app->fired = 1;
	for (index = 0; index < length; index++) {
		JSValue result = JS_Call(app->ctx, app->callbacks[index], JS_UNDEFINED, 0, NULL);
		if (JS_IsException(result)) { ajo_loop_dump_exception(app->ctx); } else { JS_FreeValue(app->ctx, result); }
	}
}

static JSValue ajo_app_object(JSContext *ctx, AjoApp *state) {
	JSValue app = JS_NewObject(ctx), arguments = JS_NewArray(ctx), value = JS_UNDEFINED; int index; const char *data; struct stat info;
	if (JS_IsException(app) || JS_IsException(arguments)) { goto failed; }
	data = getenv("AJO_DATA");
	if (data) {
		state->data = realpath(data, NULL);
		if (!state->data || stat(state->data, &info) < 0 || !S_ISDIR(info.st_mode)) { JS_ThrowInternalError(ctx, "AJO_DATA must name an existing directory"); goto failed; }
	}
	for (index = 0; index < state->argc; index++) {
		if (JS_SetPropertyUint32(ctx, arguments, (uint32_t)index, JS_NewString(ctx, state->argv[index])) < 0) { goto failed; }
	}
	if (JS_FreezeObject(ctx, arguments) < 0) { goto failed; }
	value = JS_NewCFunction(ctx, ajo_app_env, "env", 1); if (ajo_app_put(ctx, app, "env", &value) < 0) { goto failed; }
	value = JS_NewString(ctx, state->root); if (ajo_app_put(ctx, app, "root", &value) < 0) { goto failed; }
	value = state->data ? JS_NewString(ctx, state->data) : JS_UNDEFINED; if (ajo_app_put(ctx, app, "data", &value) < 0) { goto failed; }
	value = arguments; arguments = JS_UNDEFINED; if (ajo_app_put(ctx, app, "argv", &value) < 0) { goto failed; }
	value = JS_NewCFunction(ctx, ajo_app_on_shutdown, "onShutdown", 1); if (ajo_app_put(ctx, app, "onShutdown", &value) < 0 || JS_FreezeObject(ctx, app) < 0) { goto failed; }
	return app;
failed:
	JS_FreeValue(ctx, value); JS_FreeValue(ctx, arguments); JS_FreeValue(ctx, app); return JS_EXCEPTION; }

static int ajo_app_exports(JSContext *ctx, JSModuleDef *module) {
	AjoApp *app = ajo_app_state(ctx); JSValue object;
	if (!app) { return JS_ThrowInternalError(ctx, "runtime:app is not configured"), -1; }
	object = ajo_app_object(ctx, app); if (JS_IsException(object)) { return -1; }
	if (ajo_loop_on_shutdown(app->loop, ajo_app_shutdown, app) < 0) { JS_FreeValue(ctx, object); JS_ThrowInternalError(ctx, "cannot register app lifecycle"); return -1; }
	app->registered = 1; return JS_SetModuleExport(ctx, module, AJO_APP_DEFAULT_EXPORT, object); }

JSModuleDef *ajo_app_module_init(JSContext *ctx) {
	JSModuleDef *module = JS_NewCModule(ctx, AJO_APP_MODULE, ajo_app_exports);
	return !module || JS_AddModuleExport(ctx, module, AJO_APP_DEFAULT_EXPORT) < 0 ? NULL : module; }

int ajo_app_configure(JSContext *ctx, const char *root, char **argv, int argc) {
	AjoApp *app; struct stat info; char *resolved;
	if (ajo_app_state(ctx)) { return JS_ThrowInternalError(ctx, "runtime:app is already configured"), -1; }
	resolved = realpath(root, NULL);
	if (!resolved || stat(resolved, &info) < 0 || !S_ISDIR(info.st_mode)) { free(resolved); return JS_ThrowInternalError(ctx, "artifact root must name an existing directory"), -1; }
	app = calloc(1, sizeof(*app)); if (!app) { free(resolved); return JS_ThrowOutOfMemory(ctx), -1; }
	app->ctx = ctx; app->loop = JS_GetContextOpaque(ctx); app->root = resolved; app->argv = argv; app->argc = argc;
	JS_SetRuntimeOpaque(JS_GetRuntime(ctx), app); return 0; }

void ajo_app_cleanup(JSContext *ctx) {
	AjoApp *app = ajo_app_state(ctx); size_t index; if (!app) { return; }
	if (app->registered) { ajo_loop_off_shutdown(app->loop, ajo_app_shutdown, app); }
	for (index = 0; index < app->callback_count; index++) { JS_FreeValue(ctx, app->callbacks[index]); }
	free(app->callbacks); free(app->data); free(app->root); free(app); JS_SetRuntimeOpaque(JS_GetRuntime(ctx), NULL); }
