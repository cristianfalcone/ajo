#ifndef AJO_RUNTIME_MODULES_H
#define AJO_RUNTIME_MODULES_H

#include "quickjs.h"

typedef JSModuleDef *AjoRuntimeModuleInit(JSContext *ctx);

JSModuleDef *ajo_http_module_init(JSContext *ctx);
JSValue ajo_static_files(JSContext *ctx, JSValueConst this_value, int argc,
	JSValueConst *argv);

#define AJO_HTTP_MODULE "runtime:http"
#define AJO_HTTP_SERVE_EXPORT "serve"
#define AJO_HTTP_FILES_EXPORT "files"
#define AJO_RUNTIME_MODULES(X) \
	X(AJO_HTTP_MODULE, ajo_http_module_init, AJO_HTTP_SERVE_EXPORT, AJO_HTTP_FILES_EXPORT)

#endif
