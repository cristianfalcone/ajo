#ifndef AJO_RUNTIME_MODULES_H
#define AJO_RUNTIME_MODULES_H

#include "quickjs.h"

typedef JSModuleDef *AjoRuntimeModuleInit(JSContext *ctx);

JSModuleDef *ajo_http_module_init(JSContext *ctx);
JSModuleDef *ajo_app_module_init(JSContext *ctx);
int ajo_app_configure(JSContext *ctx, const char *root, char **argv, int argc);
void ajo_app_cleanup(JSContext *ctx);
JSValue ajo_static_files(JSContext *ctx, JSValueConst this_value, int argc,
	JSValueConst *argv);

#define AJO_HTTP_MODULE "runtime:http"
#define AJO_HTTP_SERVE_EXPORT "serve"
#define AJO_HTTP_FILES_EXPORT "files"
#define AJO_APP_MODULE "runtime:app"
#define AJO_APP_DEFAULT_EXPORT "default"
#define AJO_RUNTIME_MODULES(X) \
	X(AJO_HTTP_MODULE, ajo_http_module_init, AJO_HTTP_SERVE_EXPORT, AJO_HTTP_FILES_EXPORT) \
	X(AJO_APP_MODULE, ajo_app_module_init, AJO_APP_DEFAULT_EXPORT, NULL)

#endif
