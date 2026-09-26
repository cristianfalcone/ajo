#define _GNU_SOURCE 1
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>
#include "loop.h"
#include "modules.h"

typedef struct {
	JSContext *ctx; AjoLoop *loop; char *root; const char *data; char **argv; int argc, fired, registered;
	JSValue *callbacks; size_t callback_count; struct timespec started;
	AjoRuntimeAuthority authority;
} AjoApp; /* Owns root and every callback value; data and argv are borrowed from main. */

static AjoApp *ajo_app_state(JSContext *ctx) { return JS_GetRuntimeOpaque(JS_GetRuntime(ctx)); }
static int ajo_app_put(JSContext *ctx, JSValueConst object, const char *name, JSValue *value) {
	int result = JS_DefinePropertyValueStr(ctx, object, name, *value, JS_PROP_ENUMERABLE); *value = JS_UNDEFINED; return result; }

static JSValue ajo_app_env(JSContext *ctx, JSValueConst this_value, int argc, JSValueConst *argv) {
	const char *name, *value; JSValue result; (void)this_value;
	if (argc != 1 || !JS_IsString(argv[0])) { return JS_ThrowTypeError(ctx, "environment name must be a string"); }
	name = JS_ToCString(ctx, argv[0]); if (!name) { return JS_EXCEPTION; }
	value = getenv(name); result = value ? JS_NewString(ctx, value) : JS_UNDEFINED; JS_FreeCString(ctx, name); return result; }

static JSValue ajo_app_hostname(JSContext *ctx, JSValueConst this_value, int argc, JSValueConst *argv) {
	char name[256]; (void)this_value; (void)argv;
	if (argc) { return JS_ThrowTypeError(ctx, "hostname takes no arguments"); }
	if (gethostname(name, sizeof(name)) < 0) { return JS_ThrowInternalError(ctx, "gethostname failed: %s", strerror(errno)); }
	name[sizeof(name) - 1] = 0; return JS_NewString(ctx, name); }

static JSValue ajo_app_uptime(JSContext *ctx, JSValueConst this_value, int argc, JSValueConst *argv) {
	AjoApp *app = ajo_app_state(ctx); struct timespec now; double seconds; (void)this_value; (void)argv;
	if (argc) { return JS_ThrowTypeError(ctx, "uptimeSeconds takes no arguments"); }
	if (!app || clock_gettime(CLOCK_MONOTONIC, &now) < 0) { return JS_ThrowInternalError(ctx, "monotonic clock failed"); }
	seconds = (double)(now.tv_sec - app->started.tv_sec) + (double)(now.tv_nsec - app->started.tv_nsec) / 1000000000.0;
	return JS_NewFloat64(ctx, seconds < 0 ? 0 : seconds); }

static JSValue ajo_app_rss(JSContext *ctx, JSValueConst this_value, int argc, JSValueConst *argv) {
	FILE *file; char line[256]; unsigned long long kib = 0; int found = 0, failed = 0; (void)this_value; (void)argv;
	if (argc) { return JS_ThrowTypeError(ctx, "rssBytes takes no arguments"); }
	file = fopen("/proc/self/status", "r");
	if (!file) { return JS_ThrowInternalError(ctx, "cannot read /proc/self/status: %s", strerror(errno)); }
	while (fgets(line, sizeof(line), file)) {
		if (sscanf(line, "VmRSS: %llu kB", &kib) == 1) { found = 1; break; }
	}
	if (ferror(file)) { failed = 1; }
	if (fclose(file)) { failed = 1; }
	if (failed) { return JS_ThrowInternalError(ctx, "cannot read /proc/self/status"); }
	if (!found || kib > (unsigned long long)INT64_MAX / 1024) { return JS_ThrowInternalError(ctx, "VmRSS is missing or invalid"); }
	return JS_NewInt64(ctx, (int64_t)(kib * 1024)); }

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
	JSValue app = JS_NewObject(ctx), arguments = JS_NewArray(ctx), value = JS_UNDEFINED; int index;
	if (JS_IsException(app) || JS_IsException(arguments)) { goto failed; }
	for (index = 0; index < state->argc; index++) {
		if (JS_SetPropertyUint32(ctx, arguments, (uint32_t)index, JS_NewString(ctx, state->argv[index])) < 0) { goto failed; }
	}
	if (JS_FreezeObject(ctx, arguments) < 0) { goto failed; }
	value = JS_NewCFunction(ctx, ajo_app_env, "env", 1); if (ajo_app_put(ctx, app, "env", &value) < 0) { goto failed; }
	value = JS_NewString(ctx, state->root); if (ajo_app_put(ctx, app, "root", &value) < 0) { goto failed; }
	value = state->data ? JS_NewString(ctx, state->data) : JS_UNDEFINED; if (ajo_app_put(ctx, app, "data", &value) < 0) { goto failed; }
	value = arguments; arguments = JS_UNDEFINED; if (ajo_app_put(ctx, app, "argv", &value) < 0) { goto failed; }
	value = JS_NewCFunction(ctx, ajo_app_hostname, "hostname", 0); if (ajo_app_put(ctx, app, "hostname", &value) < 0) { goto failed; }
	value = JS_NewCFunction(ctx, ajo_app_uptime, "uptimeSeconds", 0); if (ajo_app_put(ctx, app, "uptimeSeconds", &value) < 0) { goto failed; }
	value = JS_NewCFunction(ctx, ajo_app_rss, "rssBytes", 0); if (ajo_app_put(ctx, app, "rssBytes", &value) < 0) { goto failed; }
	value = JS_NewCFunction(ctx, ajo_app_on_shutdown, "onShutdown", 1); if (ajo_app_put(ctx, app, "onShutdown", &value) < 0 || JS_FreezeObject(ctx, app) < 0) { goto failed; }
	return app;
failed:
	JS_FreeValue(ctx, value); JS_FreeValue(ctx, arguments); JS_FreeValue(ctx, app); return JS_EXCEPTION; }

static int ajo_app_exports(JSContext *ctx, JSModuleDef *module) {
	AjoApp *app = ajo_app_state(ctx); JSValue object;
	if (!app) { return JS_ThrowInternalError(ctx, "runtime:app is not configured"), -1; }
	object = ajo_app_object(ctx, app); if (JS_IsException(object)) { return -1; }
	if (ajo_loop_on_shutdown(app->loop, ajo_app_shutdown, app) < 0) { JS_FreeValue(ctx, object); JS_ThrowInternalError(ctx, "cannot register app lifecycle"); return -1; }
	app->registered = 1; return JS_SetModuleExport(ctx, module, "default", object); }

JSModuleDef *ajo_app_module_init(JSContext *ctx, const char *name) {
	return JS_NewCModule(ctx, name, ajo_app_exports); }

/* Opens every validated root once; fs, sqlite, age, pages and static
   resolve beneath these descriptors for the App's lifetime. */
static int ajo_app_roots(JSContext *ctx, AjoApp *app) {
	size_t count = app->authority.fs_root_count, index;
	app->authority.roots = calloc(count + 1, sizeof(*app->authority.roots));
	if (!app->authority.roots) { return JS_ThrowOutOfMemory(ctx), -1; }
	for (index = 0; index <= count; index++) { app->authority.roots[index].fd = -1; }
	for (index = 0; index <= count; index++) {
		AjoFsRoot *root = &app->authority.roots[index];
		root->path = index < count ? app->authority.fs_roots[index] : app->root; root->length = strlen(root->path);
		root->fd = open(root->path, O_PATH | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
		if (root->fd < 0) { return JS_ThrowInternalError(ctx, "cannot open declared root %s: %s", root->path, strerror(errno)), -1; }
	}
	return 0; }

static void ajo_app_roots_close(AjoApp *app) {
	size_t index;
	if (app->authority.roots) for (index = 0; index <= app->authority.fs_root_count; index++) {
		if (app->authority.roots[index].fd >= 0) { close(app->authority.roots[index].fd); }
	}
	free(app->authority.roots); }

int ajo_app_configure(JSContext *ctx, const char *root, const char *data, char **argv, int argc,
	const AjoRuntimeAuthority *authority, const struct timespec *started) {
	AjoApp *app; struct stat info; char *resolved;
	if (ajo_app_state(ctx)) { return JS_ThrowInternalError(ctx, "runtime:app is already configured"), -1; }
	resolved = realpath(root, NULL);
	if (!resolved || stat(resolved, &info) < 0 || !S_ISDIR(info.st_mode)) { free(resolved); return JS_ThrowInternalError(ctx, "artifact root must name an existing directory"), -1; }
	app = calloc(1, sizeof(*app)); if (!app) { free(resolved); return JS_ThrowOutOfMemory(ctx), -1; }
	app->ctx = ctx; app->loop = JS_GetContextOpaque(ctx); app->root = resolved; app->data = data; app->argv = argv; app->argc = argc;
	if (started) { app->started = *started; }
	else if (clock_gettime(CLOCK_MONOTONIC, &app->started) < 0) { free(resolved); free(app); return JS_ThrowInternalError(ctx, "monotonic clock failed"), -1; }
	if (authority) { app->authority = *authority; }
	if (ajo_app_roots(ctx, app) < 0) { ajo_app_roots_close(app); free(resolved); free(app); return -1; }
	JS_SetRuntimeOpaque(JS_GetRuntime(ctx), app); return 0; }

const AjoRuntimeAuthority *ajo_app_authority(JSContext *ctx) {
	AjoApp *app = ajo_app_state(ctx); return app ? &app->authority : NULL; }

void ajo_app_cleanup(JSContext *ctx) {
	AjoApp *app = ajo_app_state(ctx); size_t index; if (!app) { return; }
	if (app->registered) { ajo_loop_off_shutdown(app->loop, ajo_app_shutdown, app); }
	for (index = 0; index < app->callback_count; index++) { JS_FreeValue(ctx, app->callbacks[index]); }
	ajo_app_roots_close(app); free(app->callbacks); free(app->root); free(app); JS_SetRuntimeOpaque(JS_GetRuntime(ctx), NULL); }
