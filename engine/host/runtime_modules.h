#ifndef AJO_RUNTIME_MODULES_H
#define AJO_RUNTIME_MODULES_H

#include "quickjs.h"

typedef JSModuleDef *AjoRuntimeModuleInit(JSContext *ctx);

JSModuleDef *ajo_http_module_init(JSContext *ctx);

#define AJO_HTTP_MODULE "runtime:http"
#define AJO_HTTP_EXPORT "serve"
#define AJO_RUNTIME_MODULES(X) \
	X(AJO_HTTP_MODULE, ajo_http_module_init, AJO_HTTP_EXPORT)

#endif
