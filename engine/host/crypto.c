#include <errno.h>
#include <math.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/random.h>
#include "quickjs.h"
#include "pool.h"
#include "runtime_modules.h"

typedef struct {
	uint32_t state[8];
	uint64_t length;
	uint8_t block[64];
	size_t used;
} AjoSha256;
typedef struct { AjoSha256 inner, outer; int hmac, done; } AjoCryptoContext; /* Owned by its JSClass object. */
typedef struct { const uint8_t *data; size_t length; const char *owned; } AjoCryptoBytes; /* Borrows Uint8Array data; owns string data. */
typedef struct { AjoPool *pool; } AjoCryptoModule; /* Owned by the hidden module holder. */
static JSClassID ajo_crypto_context_class, ajo_crypto_module_class;
static const uint32_t ajo_sha256_constants[64] = {
	0x428a2f98u, 0x71374491u, 0xb5c0fbcfu, 0xe9b5dba5u, 0x3956c25bu, 0x59f111f1u, 0x923f82a4u, 0xab1c5ed5u,
	0xd807aa98u, 0x12835b01u, 0x243185beu, 0x550c7dc3u, 0x72be5d74u, 0x80deb1feu, 0x9bdc06a7u, 0xc19bf174u,
	0xe49b69c1u, 0xefbe4786u, 0x0fc19dc6u, 0x240ca1ccu, 0x2de92c6fu, 0x4a7484aau, 0x5cb0a9dcu, 0x76f988dau,
	0x983e5152u, 0xa831c66du, 0xb00327c8u, 0xbf597fc7u, 0xc6e00bf3u, 0xd5a79147u, 0x06ca6351u, 0x14292967u,
	0x27b70a85u, 0x2e1b2138u, 0x4d2c6dfcu, 0x53380d13u, 0x650a7354u, 0x766a0abbu, 0x81c2c92eu, 0x92722c85u,
	0xa2bfe8a1u, 0xa81a664bu, 0xc24b8b70u, 0xc76c51a3u, 0xd192e819u, 0xd6990624u, 0xf40e3585u, 0x106aa070u,
	0x19a4c116u, 0x1e376c08u, 0x2748774cu, 0x34b0bcb5u, 0x391c0cb3u, 0x4ed8aa4au, 0x5b9cca4fu, 0x682e6ff3u,
	0x748f82eeu, 0x78a5636fu, 0x84c87814u, 0x8cc70208u, 0x90befffau, 0xa4506cebu, 0xbef9a3f7u, 0xc67178f2u
};
static uint32_t ajo_rotate_right(uint32_t value, int shift) { return (value >> shift) | (value << (32 - shift)); }
static void ajo_crypto_clear(void *data, size_t length) {
	volatile uint8_t *bytes = data;
	while (length) { bytes[--length] = 0; }
}
static void ajo_sha256_transform(AjoSha256 *sha, const uint8_t block[64]) {
	uint32_t words[64], a, b, c, d, e, f, g, h, first, second;
	int index;
	for (index = 0; index < 16; index++) {
		words[index] = (uint32_t)block[index * 4] << 24 | (uint32_t)block[index * 4 + 1] << 16 |
			(uint32_t)block[index * 4 + 2] << 8 | block[index * 4 + 3];
	}
	for (; index < 64; index++) {
		first = ajo_rotate_right(words[index - 15], 7) ^ ajo_rotate_right(words[index - 15], 18) ^ (words[index - 15] >> 3);
		second = ajo_rotate_right(words[index - 2], 17) ^ ajo_rotate_right(words[index - 2], 19) ^ (words[index - 2] >> 10);
		words[index] = words[index - 16] + first + words[index - 7] + second;
	}
	a = sha->state[0]; b = sha->state[1]; c = sha->state[2]; d = sha->state[3];
	e = sha->state[4]; f = sha->state[5]; g = sha->state[6]; h = sha->state[7];
	for (index = 0; index < 64; index++) {
		first = ajo_rotate_right(e, 6) ^ ajo_rotate_right(e, 11) ^ ajo_rotate_right(e, 25);
		first += (e & f) ^ (~e & g); first += h + ajo_sha256_constants[index] + words[index];
		second = ajo_rotate_right(a, 2) ^ ajo_rotate_right(a, 13) ^ ajo_rotate_right(a, 22);
		second += (a & b) ^ (a & c) ^ (b & c);
		h = g; g = f; f = e; e = d + first; d = c; c = b; b = a; a = first + second;
	}
	sha->state[0] += a; sha->state[1] += b; sha->state[2] += c; sha->state[3] += d;
	sha->state[4] += e; sha->state[5] += f; sha->state[6] += g; sha->state[7] += h;
}
static void ajo_sha256_init(AjoSha256 *sha) {
	static const uint32_t initial[8] = { 0x6a09e667u, 0xbb67ae85u, 0x3c6ef372u, 0xa54ff53au,
		0x510e527fu, 0x9b05688cu, 0x1f83d9abu, 0x5be0cd19u };
	memcpy(sha->state, initial, sizeof(initial)); sha->length = 0; sha->used = 0;
}
static void ajo_sha256_update(AjoSha256 *sha, const uint8_t *data, size_t length) {
	size_t take;
	sha->length += length;
	if (sha->used) {
		take = 64 - sha->used;
		if (take > length) { take = length; }
		memcpy(sha->block + sha->used, data, take); sha->used += take; data += take; length -= take;
		if (sha->used == 64) { ajo_sha256_transform(sha, sha->block); sha->used = 0; }
	}
	while (length >= 64) { ajo_sha256_transform(sha, data); data += 64; length -= 64; }
	if (length) { memcpy(sha->block, data, length); sha->used = length; }
}
static void ajo_sha256_final(AjoSha256 *sha, uint8_t output[32]) {
	uint64_t bits = sha->length * 8; int index;
	sha->block[sha->used++] = 0x80;
	if (sha->used > 56) {
		memset(sha->block + sha->used, 0, 64 - sha->used); ajo_sha256_transform(sha, sha->block); sha->used = 0;
	}
	memset(sha->block + sha->used, 0, 56 - sha->used);
	for (index = 0; index < 8; index++) { sha->block[63 - index] = (uint8_t)(bits >> (index * 8)); }
	ajo_sha256_transform(sha, sha->block);
	for (index = 0; index < 8; index++) {
		output[index * 4] = (uint8_t)(sha->state[index] >> 24); output[index * 4 + 1] = (uint8_t)(sha->state[index] >> 16);
		output[index * 4 + 2] = (uint8_t)(sha->state[index] >> 8); output[index * 4 + 3] = (uint8_t)sha->state[index];
	}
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
static int ajo_crypto_bytes(JSContext *ctx, JSValueConst value, const char *name, AjoCryptoBytes *bytes) {
	memset(bytes, 0, sizeof(*bytes));
	if (JS_IsString(value)) {
		bytes->owned = JS_ToCStringLen(ctx, &bytes->length, value); bytes->data = (const uint8_t *)bytes->owned;
		return bytes->owned ? 0 : -1;
	}
	if (JS_GetTypedArrayType(value) != JS_TYPED_ARRAY_UINT8) { JS_ThrowTypeError(ctx, "%s must be a Uint8Array or string", name); return -1; }
	bytes->data = JS_GetUint8Array(ctx, &bytes->length, value); return bytes->data ? 0 : -1;
}
static void ajo_crypto_bytes_free(JSContext *ctx, AjoCryptoBytes *bytes) { JS_FreeCString(ctx, bytes->owned); }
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
	length = first_length < second_length ? first_length : second_length; difference = first_length ^ second_length;
	for (index = 0; index < length; index++) { difference |= first[index] ^ second[index]; }
	return JS_NewBool(ctx, difference == 0);
}
static void ajo_crypto_context_finalizer(JSRuntime *runtime, JSValueConst value) {
	AjoCryptoContext *context = JS_GetOpaque(value, ajo_crypto_context_class); (void)runtime;
	if (context) { ajo_crypto_clear(context, sizeof(*context)); free(context); }
}
static void ajo_crypto_module_finalizer(JSRuntime *runtime, JSValueConst value) {
	AjoCryptoModule *module = JS_GetOpaque(value, ajo_crypto_module_class); (void)runtime;
	if (module) { ajo_pool_free(module->pool); free(module); }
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
	JS_CFUNC_DEF(AJO_CRYPTO_CREATE_HMAC_EXPORT, 2, ajo_create_hmac)
};
static const JSClassDef ajo_crypto_context_definition = { "AjoCryptoContext", ajo_crypto_context_finalizer, NULL, NULL, NULL };
static const JSClassDef ajo_crypto_module_definition = { "AjoCryptoModule", ajo_crypto_module_finalizer, NULL, NULL, NULL };
static int ajo_crypto_exports(JSContext *ctx, JSModuleDef *module) {
	JSValue holder = JS_GetModulePrivateValue(ctx, module), hash, argon_verify, verify;
	int result;
	if (JS_IsException(holder)) { return -1; }
	hash = JS_NewCFunctionData2(ctx, ajo_argon2_hash, AJO_CRYPTO_ARGON2_HASH_EXPORT, 1, 0, 1, (JSValueConst *)&holder);
	argon_verify = JS_NewCFunctionData2(ctx, ajo_argon2_verify, AJO_CRYPTO_ARGON2_VERIFY_EXPORT, 2, 0, 1, (JSValueConst *)&holder);
	verify = JS_NewCFunction(ctx, ajo_verify_signature, AJO_CRYPTO_VERIFY_EXPORT, 3);
	if (JS_IsException(hash) || JS_IsException(argon_verify) || JS_IsException(verify)) { JS_FreeValue(ctx, hash); JS_FreeValue(ctx, argon_verify); JS_FreeValue(ctx, verify); JS_FreeValue(ctx, holder); return -1; }
	result = JS_SetModuleExportList(ctx, module, ajo_crypto_functions, sizeof(ajo_crypto_functions) / sizeof(*ajo_crypto_functions));
	if (!result) { result = JS_SetModuleExport(ctx, module, AJO_CRYPTO_ARGON2_HASH_EXPORT, hash); hash = JS_UNDEFINED; }
	if (!result) { result = JS_SetModuleExport(ctx, module, AJO_CRYPTO_ARGON2_VERIFY_EXPORT, argon_verify); argon_verify = JS_UNDEFINED; }
	if (!result) { result = JS_SetModuleExport(ctx, module, AJO_CRYPTO_VERIFY_EXPORT, verify); verify = JS_UNDEFINED; }
	JS_FreeValue(ctx, hash); JS_FreeValue(ctx, argon_verify); JS_FreeValue(ctx, verify); JS_FreeValue(ctx, holder); return result;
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
	state->pool = loop ? ajo_pool_new(loop, ctx) : NULL;
	if (!state->pool) { code = errno ? errno : ENOMEM; free(state); JS_ThrowInternalError(ctx, "cannot create crypto worker pool: %s", strerror(code)); return NULL; }
	holder = JS_NewObjectClass(ctx, ajo_crypto_module_class);
	if (JS_IsException(holder) || JS_SetOpaque(holder, state) < 0) { JS_FreeValue(ctx, holder); ajo_pool_free(state->pool); free(state); return NULL; }
	module = JS_NewCModule(ctx, AJO_CRYPTO_MODULE, ajo_crypto_exports);
	if (!module) { JS_FreeValue(ctx, holder); return NULL; }
	JS_SetModulePrivateValue(ctx, module, holder); return module;
}
