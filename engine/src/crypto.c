#include <errno.h>
#include <math.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/random.h>
#include "quickjs.h"
#include "pool.h"
#include "modules.h"
#include "runtime.internal.h"
#include "sha256.h"

typedef struct { AjoSha256 inner, outer; int hmac, done; } AjoCryptoContext; /* Owned by its JSClass object. */
typedef struct { const uint8_t *data; size_t length; uint8_t *owned; } AjoCryptoBytes; /* Borrows Uint8Array data; owns normalized string data. */
typedef struct { AjoPool *pool; } AjoCryptoModule; /* Holder-owned state; borrows the shared pool. */
static JSClassID ajo_crypto_context_class, ajo_crypto_module_class;
static void ajo_crypto_clear(void *data, size_t length) {
	volatile uint8_t *bytes = data;
	while (length) { bytes[--length] = 0; }
}
static void ajo_hmac_init(AjoCryptoContext *context, const uint8_t *key, size_t length) {
	uint8_t pad[64] = {0}, digest[32]; AjoSha256 sha; int index;
	if (length > 64) {
		ajo_sha256_init(&sha); ajo_sha256_update(&sha, key, length); ajo_sha256_final(&sha, digest);
		memcpy(pad, digest, sizeof(digest)); ajo_crypto_clear(&sha, sizeof(sha)); ajo_crypto_clear(digest, sizeof(digest));
	} else if (length) { memcpy(pad, key, length); }
	for (index = 0; index < 64; index++) { pad[index] ^= 0x36; }
	ajo_sha256_init(&context->inner); ajo_sha256_update(&context->inner, pad, sizeof(pad));
	for (index = 0; index < 64; index++) { pad[index] ^= 0x36 ^ 0x5c; }
	ajo_sha256_init(&context->outer); ajo_sha256_update(&context->outer, pad, sizeof(pad));
	context->hmac = 1; ajo_crypto_clear(pad, sizeof(pad));
}
static void ajo_hmac_final(AjoCryptoContext *context, uint8_t output[32]) {
	uint8_t inner[32];
	ajo_sha256_final(&context->inner, inner); ajo_sha256_update(&context->outer, inner, sizeof(inner));
	ajo_sha256_final(&context->outer, output); ajo_crypto_clear(inner, sizeof(inner));
}
/* Borrows value; bytes owns normalized string storage until free, or borrows
   Uint8Array storage for the same interval. */
static int ajo_crypto_bytes(JSContext *ctx, JSValueConst value, const char *name, AjoCryptoBytes *bytes) {
	const char *text;
	memset(bytes, 0, sizeof(*bytes));
	if (JS_IsString(value)) {
		text = JS_ToCStringLen(ctx, &bytes->length, value);
		if (!text) { return -1; }
		bytes->owned = malloc(bytes->length ? bytes->length : 1);
		if (!bytes->owned) { JS_FreeCString(ctx, text); JS_ThrowOutOfMemory(ctx); return -1; }
		memcpy(bytes->owned, text, bytes->length); JS_FreeCString(ctx, text);
		ajo_wtf8_fix_surrogates(bytes->owned, bytes->length); bytes->data = bytes->owned;
		return 0;
	}
	if (JS_GetTypedArrayType(value) != JS_TYPED_ARRAY_UINT8) { JS_ThrowTypeError(ctx, "%s must be a Uint8Array or string", name); return -1; }
	bytes->data = JS_GetUint8Array(ctx, &bytes->length, value); return bytes->data ? 0 : -1;
}
static void ajo_crypto_bytes_free(JSContext *ctx, AjoCryptoBytes *bytes) { (void)ctx; free(bytes->owned); }
static int ajo_crypto_algorithm(JSContext *ctx, JSValueConst value) {
	const char *name; size_t length; int valid;
	if (!JS_IsString(value)) { JS_ThrowTypeError(ctx, "hash algorithm must be sha256"); return -1; }
	name = JS_ToCStringLen(ctx, &length, value);
	if (!name) { return -1; }
	valid = length == 6 && !memcmp(name, "sha256", 6); JS_FreeCString(ctx, name);
	if (!valid) { JS_ThrowTypeError(ctx, "hash algorithm must be sha256"); return -1; }
	return 0;
}
static int ajo_random_fill(JSContext *ctx, uint8_t *bytes, size_t length) {
	size_t offset = 0;
	while (offset < length) {
		ssize_t count = getrandom(bytes + offset, length - offset, 0);
		if (count < 0 && errno == EINTR) { continue; }
		if (count < 0) { JS_ThrowInternalError(ctx, "getrandom failed: %s", strerror(errno)); return -1; }
		if (!count) { JS_ThrowInternalError(ctx, "getrandom returned no bytes"); return -1; }
		offset += (size_t)count;
	}
	return 0;
}
static JSValue ajo_random_bytes(JSContext *ctx, JSValueConst this_value, int argc, JSValueConst *argv) {
	double number; uint8_t *bytes; JSValue result; (void)this_value;
	if (argc != 1 || !JS_IsNumber(argv[0]) || JS_ToFloat64(ctx, &number, argv[0]) < 0 || !isfinite(number) || floor(number) != number || number < 0 || number > 1048576) {
		return JS_ThrowRangeError(ctx, "randomBytes length must be an integer from 0 to 1048576");
	}
	if (!number) { return JS_NewUint8ArrayCopy(ctx, NULL, 0); }
	bytes = malloc((size_t)number); if (!bytes) { return JS_ThrowOutOfMemory(ctx); }
	if (ajo_random_fill(ctx, bytes, (size_t)number) < 0) { ajo_crypto_clear(bytes, (size_t)number); free(bytes); return JS_EXCEPTION; }
	result = JS_NewUint8ArrayCopy(ctx, bytes, (size_t)number); ajo_crypto_clear(bytes, (size_t)number); free(bytes); return result;
}
static JSValue ajo_random_uuid(JSContext *ctx, JSValueConst this_value, int argc, JSValueConst *argv) {
	static const char hex[] = "0123456789abcdef"; uint8_t bytes[16]; char uuid[37]; int source, target = 0;
	(void)this_value; (void)argc; (void)argv;
	if (ajo_random_fill(ctx, bytes, sizeof(bytes)) < 0) { return JS_EXCEPTION; }
	bytes[6] = (bytes[6] & 0x0f) | 0x40; bytes[8] = (bytes[8] & 0x3f) | 0x80;
	for (source = 0; source < 16; source++) {
		if (source == 4 || source == 6 || source == 8 || source == 10) { uuid[target++] = '-'; }
		uuid[target++] = hex[bytes[source] >> 4]; uuid[target++] = hex[bytes[source] & 15];
	}
	uuid[target] = '\0'; ajo_crypto_clear(bytes, sizeof(bytes)); return JS_NewString(ctx, uuid);
}
static JSValue ajo_sha256(JSContext *ctx, JSValueConst this_value, int argc, JSValueConst *argv) {
	AjoCryptoBytes input; AjoSha256 sha; uint8_t output[32]; JSValue result; (void)this_value;
	if (argc != 1) { return JS_ThrowTypeError(ctx, "sha256 requires data"); }
	if (ajo_crypto_bytes(ctx, argv[0], "data", &input) < 0) { return JS_EXCEPTION; }
	ajo_sha256_init(&sha); ajo_sha256_update(&sha, input.data, input.length); ajo_sha256_final(&sha, output); ajo_crypto_bytes_free(ctx, &input);
	result = JS_NewUint8ArrayCopy(ctx, output, sizeof(output)); ajo_crypto_clear(&sha, sizeof(sha)); ajo_crypto_clear(output, sizeof(output)); return result;
}
static JSValue ajo_hmac_sha256(JSContext *ctx, JSValueConst this_value, int argc, JSValueConst *argv) {
	AjoCryptoBytes key, input; AjoCryptoContext context = {0}; uint8_t output[32]; JSValue result; (void)this_value;
	if (argc != 2) { return JS_ThrowTypeError(ctx, "hmacSha256 requires key and data"); }
	if (ajo_crypto_bytes(ctx, argv[0], "key", &key) < 0) { return JS_EXCEPTION; }
	if (ajo_crypto_bytes(ctx, argv[1], "data", &input) < 0) { ajo_crypto_bytes_free(ctx, &key); return JS_EXCEPTION; }
	ajo_hmac_init(&context, key.data, key.length); ajo_sha256_update(&context.inner, input.data, input.length); ajo_hmac_final(&context, output);
	ajo_crypto_bytes_free(ctx, &input); ajo_crypto_bytes_free(ctx, &key); result = JS_NewUint8ArrayCopy(ctx, output, sizeof(output));
	ajo_crypto_clear(&context, sizeof(context)); ajo_crypto_clear(output, sizeof(output)); return result;
}
static JSValue ajo_timing_safe_equal(JSContext *ctx, JSValueConst this_value, int argc, JSValueConst *argv) {
	const uint8_t *first, *second; size_t first_length, second_length, length, index; volatile size_t difference; (void)this_value;
	if (argc != 2 || JS_GetTypedArrayType(argv[0]) != JS_TYPED_ARRAY_UINT8 || JS_GetTypedArrayType(argv[1]) != JS_TYPED_ARRAY_UINT8) {
		return JS_ThrowTypeError(ctx, "timingSafeEqual requires two Uint8Arrays");
	}
	first = JS_GetUint8Array(ctx, &first_length, argv[0]); second = JS_GetUint8Array(ctx, &second_length, argv[1]);
	if (!first || !second) { return JS_EXCEPTION; }
	/* Comparing unequal lengths is a caller bug and leaks the length through
	   the early mismatch; the contract is equal-length inputs. */
	if (first_length != second_length) { return JS_ThrowRangeError(ctx, "timingSafeEqual requires equal-length inputs"); }
	length = first_length; difference = 0;
	for (index = 0; index < length; index++) { difference |= first[index] ^ second[index]; }
	return JS_NewBool(ctx, difference == 0);
}
static void ajo_crypto_context_finalizer(JSRuntime *runtime, JSValueConst value) {
	AjoCryptoContext *context = JS_GetOpaque(value, ajo_crypto_context_class); (void)runtime;
	if (context) { ajo_crypto_clear(context, sizeof(*context)); free(context); }
}
static void ajo_crypto_module_finalizer(JSRuntime *runtime, JSValueConst value) {
	AjoCryptoModule *module = JS_GetOpaque(value, ajo_crypto_module_class); (void)runtime;
	free(module);
}
AjoPool *ajo_crypto_module_pool(JSValueConst holder) {
	AjoCryptoModule *module = JS_GetOpaque(holder, ajo_crypto_module_class);
	return module ? module->pool : NULL;
}
static JSValue ajo_crypto_context_new(JSContext *ctx, AjoCryptoBytes *key) {
	AjoCryptoContext *context = calloc(1, sizeof(*context)); JSValue object;
	if (!context) { return JS_ThrowOutOfMemory(ctx); }
	if (key) { ajo_hmac_init(context, key->data, key->length); } else { ajo_sha256_init(&context->inner); }
	object = JS_NewObjectClass(ctx, ajo_crypto_context_class);
	if (JS_IsException(object) || JS_SetOpaque(object, context) < 0) { JS_FreeValue(ctx, object); ajo_crypto_clear(context, sizeof(*context)); free(context); return JS_EXCEPTION; }
	return object;
}
static JSValue ajo_crypto_update(JSContext *ctx, JSValueConst this_value, int argc, JSValueConst *argv) {
	AjoCryptoContext *context = JS_GetOpaque2(ctx, this_value, ajo_crypto_context_class); AjoCryptoBytes input;
	if (!context) { return JS_EXCEPTION; }
	if (context->done) { return JS_ThrowTypeError(ctx, "digest is already finalized"); }
	if (argc != 1) { return JS_ThrowTypeError(ctx, "update requires data"); }
	if (ajo_crypto_bytes(ctx, argv[0], "data", &input) < 0) { return JS_EXCEPTION; }
	ajo_sha256_update(&context->inner, input.data, input.length); ajo_crypto_bytes_free(ctx, &input); return JS_DupValue(ctx, this_value);
}
static JSValue ajo_crypto_digest(JSContext *ctx, JSValueConst this_value, int argc, JSValueConst *argv) {
	AjoCryptoContext *context = JS_GetOpaque2(ctx, this_value, ajo_crypto_context_class); uint8_t output[32]; JSValue result; (void)argv;
	if (!context) { return JS_EXCEPTION; }
	if (argc) { return JS_ThrowTypeError(ctx, "digest takes no arguments"); }
	if (context->done) { return JS_ThrowTypeError(ctx, "digest is already finalized"); }
	if (context->hmac) { ajo_hmac_final(context, output); } else { ajo_sha256_final(&context->inner, output); }
	context->done = 1; result = JS_NewUint8ArrayCopy(ctx, output, sizeof(output)); ajo_crypto_clear(&context->inner, sizeof(context->inner));
	ajo_crypto_clear(&context->outer, sizeof(context->outer)); ajo_crypto_clear(output, sizeof(output)); return result;
}
static JSValue ajo_create_hash(JSContext *ctx, JSValueConst this_value, int argc, JSValueConst *argv) {
	(void)this_value;
	if (argc != 1) { return JS_ThrowTypeError(ctx, "createHash requires an algorithm"); }
	if (ajo_crypto_algorithm(ctx, argv[0]) < 0) { return JS_EXCEPTION; }
	return ajo_crypto_context_new(ctx, NULL);
}
static JSValue ajo_create_hmac(JSContext *ctx, JSValueConst this_value, int argc, JSValueConst *argv) {
	AjoCryptoBytes key; JSValue result; (void)this_value;
	if (argc != 2) { return JS_ThrowTypeError(ctx, "createHmac requires an algorithm and key"); }
	if (ajo_crypto_algorithm(ctx, argv[0]) < 0 || ajo_crypto_bytes(ctx, argv[1], "key", &key) < 0) { return JS_EXCEPTION; }
	result = ajo_crypto_context_new(ctx, &key); ajo_crypto_bytes_free(ctx, &key); return result;
}
static const JSCFunctionListEntry ajo_crypto_context_functions[] = {
	JS_CFUNC_DEF("update", 1, ajo_crypto_update), JS_CFUNC_DEF("digest", 0, ajo_crypto_digest)
};
static const JSCFunctionListEntry ajo_crypto_functions[] = {
	JS_CFUNC_DEF(AJO_CRYPTO_RANDOM_BYTES_EXPORT, 1, ajo_random_bytes), JS_CFUNC_DEF(AJO_CRYPTO_RANDOM_UUID_EXPORT, 0, ajo_random_uuid),
	JS_CFUNC_DEF(AJO_CRYPTO_SHA256_EXPORT, 1, ajo_sha256), JS_CFUNC_DEF(AJO_CRYPTO_HMAC_SHA256_EXPORT, 2, ajo_hmac_sha256),
	JS_CFUNC_DEF(AJO_CRYPTO_TIMING_SAFE_EQUAL_EXPORT, 2, ajo_timing_safe_equal), JS_CFUNC_DEF(AJO_CRYPTO_CREATE_HASH_EXPORT, 1, ajo_create_hash),
	JS_CFUNC_DEF(AJO_CRYPTO_CREATE_HMAC_EXPORT, 2, ajo_create_hmac),
	JS_CFUNC_DEF(AJO_CRYPTO_AGE_ENCRYPT_FILE_EXPORT, 3, ajo_age_encrypt_file),
	JS_CFUNC_DEF(AJO_CRYPTO_GENERATE_KEY_PAIR_EXPORT, 0, ajo_generate_key_pair),
	JS_CFUNC_DEF(AJO_CRYPTO_SIGN_EXPORT, 2, ajo_sign_message)
};
static const JSClassDef ajo_crypto_context_definition = { "AjoCryptoContext", ajo_crypto_context_finalizer, NULL, NULL, NULL };
static const JSClassDef ajo_crypto_module_definition = { "AjoCryptoModule", ajo_crypto_module_finalizer, NULL, NULL, NULL };
static int ajo_crypto_exports(JSContext *ctx, JSModuleDef *module) {
	JSValue holder = JS_GetModulePrivateValue(ctx, module), hash, argon_verify, validate, verify;
	int result;
	if (JS_IsException(holder)) { return -1; }
	hash = JS_NewCFunctionData2(ctx, ajo_argon2_hash, AJO_CRYPTO_ARGON2_HASH_EXPORT, 1, 0, 1, (JSValueConst *)&holder);
	argon_verify = JS_NewCFunctionData2(ctx, ajo_argon2_verify, AJO_CRYPTO_ARGON2_VERIFY_EXPORT, 2, 0, 1, (JSValueConst *)&holder);
	validate = JS_NewCFunction(ctx, ajo_validate_public_key, AJO_CRYPTO_VALIDATE_PUBLIC_KEY_EXPORT, 1);
	verify = JS_NewCFunction(ctx, ajo_verify_signature, AJO_CRYPTO_VERIFY_EXPORT, 3);
	if (JS_IsException(hash) || JS_IsException(argon_verify) || JS_IsException(validate) || JS_IsException(verify)) { JS_FreeValue(ctx, hash); JS_FreeValue(ctx, argon_verify); JS_FreeValue(ctx, validate); JS_FreeValue(ctx, verify); JS_FreeValue(ctx, holder); return -1; }
	result = JS_SetModuleExportList(ctx, module, ajo_crypto_functions, sizeof(ajo_crypto_functions) / sizeof(*ajo_crypto_functions));
	if (!result) { result = JS_SetModuleExport(ctx, module, AJO_CRYPTO_ARGON2_HASH_EXPORT, hash); hash = JS_UNDEFINED; }
	if (!result) { result = JS_SetModuleExport(ctx, module, AJO_CRYPTO_ARGON2_VERIFY_EXPORT, argon_verify); argon_verify = JS_UNDEFINED; }
	if (!result) { result = JS_SetModuleExport(ctx, module, AJO_CRYPTO_VALIDATE_PUBLIC_KEY_EXPORT, validate); validate = JS_UNDEFINED; }
	if (!result) { result = JS_SetModuleExport(ctx, module, AJO_CRYPTO_VERIFY_EXPORT, verify); verify = JS_UNDEFINED; }
	JS_FreeValue(ctx, hash); JS_FreeValue(ctx, argon_verify); JS_FreeValue(ctx, validate); JS_FreeValue(ctx, verify); JS_FreeValue(ctx, holder); return result;
}
JSModuleDef *ajo_crypto_module_init(JSContext *ctx) {
	JSRuntime *runtime = JS_GetRuntime(ctx); AjoLoop *loop = JS_GetContextOpaque(ctx); AjoCryptoModule *state;
	JSModuleDef *module; JSValue prototype, holder; int code;
	if (!ajo_crypto_context_class) { JS_NewClassID(runtime, &ajo_crypto_context_class); }
	if (!ajo_crypto_module_class) { JS_NewClassID(runtime, &ajo_crypto_module_class); }
	if (!JS_IsRegisteredClass(runtime, ajo_crypto_context_class) && JS_NewClass(runtime, ajo_crypto_context_class, &ajo_crypto_context_definition) < 0) { return NULL; }
	if (!JS_IsRegisteredClass(runtime, ajo_crypto_module_class) && JS_NewClass(runtime, ajo_crypto_module_class, &ajo_crypto_module_definition) < 0) { return NULL; }
	prototype = JS_NewObject(ctx);
	if (JS_IsException(prototype) || JS_SetPropertyFunctionList(ctx, prototype, ajo_crypto_context_functions, sizeof(ajo_crypto_context_functions) / sizeof(*ajo_crypto_context_functions)) < 0) { JS_FreeValue(ctx, prototype); return NULL; }
	JS_SetClassProto(ctx, ajo_crypto_context_class, prototype);
	state = calloc(1, sizeof(*state));
	if (!state) { JS_ThrowOutOfMemory(ctx); return NULL; }
	state->pool = loop ? ajo_pool_shared(loop, ctx) : NULL;
	if (!state->pool) { code = errno ? errno : ENOMEM; free(state); JS_ThrowInternalError(ctx, "cannot create crypto worker pool: %s", strerror(code)); return NULL; }
	holder = JS_NewObjectClass(ctx, ajo_crypto_module_class);
	if (JS_IsException(holder) || JS_SetOpaque(holder, state) < 0) { JS_FreeValue(ctx, holder); free(state); return NULL; }
	module = JS_NewCModule(ctx, AJO_CRYPTO_MODULE, ajo_crypto_exports);
	if (!module) { JS_FreeValue(ctx, holder); return NULL; }
	JS_SetModulePrivateValue(ctx, module, holder); return module;
}
