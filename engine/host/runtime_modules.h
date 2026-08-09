#ifndef AJO_RUNTIME_MODULES_H
#define AJO_RUNTIME_MODULES_H

#include "quickjs.h"

typedef JSModuleDef *AjoRuntimeModuleInit(JSContext *ctx);

JSModuleDef *ajo_http_module_init(JSContext *ctx);
JSModuleDef *ajo_sqlite_module_init(JSContext *ctx);
JSModuleDef *ajo_crypto_module_init(JSContext *ctx);
JSModuleDef *ajo_net_module_init(JSContext *ctx);
JSModuleDef *ajo_app_module_init(JSContext *ctx);
int ajo_app_configure(JSContext *ctx, const char *root, char **argv, int argc);
void ajo_app_cleanup(JSContext *ctx);
JSValue ajo_static_files(JSContext *ctx, JSValueConst this_value, int argc,
	JSValueConst *argv);

#define AJO_HTTP_MODULE "runtime:http"
#define AJO_HTTP_SERVE_EXPORT "serve"
#define AJO_HTTP_FILES_EXPORT "files"
#define AJO_SQLITE_MODULE "runtime:sqlite"
#define AJO_SQLITE_DEFAULT_EXPORT "default"
#define AJO_CRYPTO_MODULE "runtime:crypto"
#define AJO_CRYPTO_RANDOM_BYTES_EXPORT "randomBytes"
#define AJO_CRYPTO_RANDOM_UUID_EXPORT "randomUUID"
#define AJO_CRYPTO_SHA256_EXPORT "sha256"
#define AJO_CRYPTO_HMAC_SHA256_EXPORT "hmacSha256"
#define AJO_CRYPTO_TIMING_SAFE_EQUAL_EXPORT "timingSafeEqual"
#define AJO_CRYPTO_CREATE_HASH_EXPORT "createHash"
#define AJO_CRYPTO_CREATE_HMAC_EXPORT "createHmac"
#define AJO_CRYPTO_ARGON2_HASH_EXPORT "argon2Hash"
#define AJO_CRYPTO_ARGON2_VERIFY_EXPORT "argon2Verify"
#define AJO_CRYPTO_VALIDATE_PUBLIC_KEY_EXPORT "validatePublicKey"
#define AJO_CRYPTO_VERIFY_EXPORT "verify"
#define AJO_NET_MODULE "runtime:net"
#define AJO_NET_REQUEST_EXPORT "request"
#define AJO_APP_MODULE "runtime:app"
#define AJO_APP_DEFAULT_EXPORT "default"
#define AJO_DEFINE_RUNTIME_EXPORTS \
	static const char *const ajo_http_export_names[] = \
		{ AJO_HTTP_SERVE_EXPORT, AJO_HTTP_FILES_EXPORT, NULL }; \
	static const char *const ajo_sqlite_export_names[] = \
		{ AJO_SQLITE_DEFAULT_EXPORT, NULL }; \
	static const char *const ajo_crypto_export_names[] = { \
		AJO_CRYPTO_RANDOM_BYTES_EXPORT, AJO_CRYPTO_RANDOM_UUID_EXPORT, \
		AJO_CRYPTO_SHA256_EXPORT, AJO_CRYPTO_HMAC_SHA256_EXPORT, \
		AJO_CRYPTO_TIMING_SAFE_EQUAL_EXPORT, AJO_CRYPTO_CREATE_HASH_EXPORT, \
		AJO_CRYPTO_CREATE_HMAC_EXPORT, AJO_CRYPTO_ARGON2_HASH_EXPORT, \
		AJO_CRYPTO_ARGON2_VERIFY_EXPORT, AJO_CRYPTO_VALIDATE_PUBLIC_KEY_EXPORT, \
		AJO_CRYPTO_VERIFY_EXPORT, NULL \
	}; \
	static const char *const ajo_net_export_names[] = \
		{ AJO_NET_REQUEST_EXPORT, NULL }; \
	static const char *const ajo_app_export_names[] = \
		{ AJO_APP_DEFAULT_EXPORT, NULL };
#define AJO_RUNTIME_MODULES(X) \
	X(AJO_HTTP_MODULE, ajo_http_module_init, ajo_http_export_names) \
	X(AJO_SQLITE_MODULE, ajo_sqlite_module_init, ajo_sqlite_export_names) \
	X(AJO_CRYPTO_MODULE, ajo_crypto_module_init, ajo_crypto_export_names) \
	X(AJO_NET_MODULE, ajo_net_module_init, ajo_net_export_names) \
	X(AJO_APP_MODULE, ajo_app_module_init, ajo_app_export_names)

struct AjoPool;
struct AjoPool *ajo_crypto_module_pool(JSValueConst holder);
JSValue ajo_argon2_hash(JSContext *ctx, JSValueConst this_value, int argc,
	JSValueConst *argv, int magic, JSValueConst *data);
JSValue ajo_argon2_verify(JSContext *ctx, JSValueConst this_value, int argc,
	JSValueConst *argv, int magic, JSValueConst *data);
JSValue ajo_validate_public_key(JSContext *ctx, JSValueConst this_value, int argc,
	JSValueConst *argv);
JSValue ajo_verify_signature(JSContext *ctx, JSValueConst this_value, int argc,
	JSValueConst *argv);

#endif
