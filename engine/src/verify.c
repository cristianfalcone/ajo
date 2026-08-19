#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <psa/crypto.h>
#include "quickjs.h"
#include "ed25519.h"
#include "modules.h"

#define AJO_VERIFY_EC 1
#define AJO_VERIFY_RSA 2
#define AJO_VERIFY_OKP 3
#define AJO_RSA_MAX_BYTES 512
#define AJO_RSA_DER_MAX 1040
#define AJO_SIGN_MESSAGE_LIMIT (8 * 1024 * 1024)

typedef struct {
	JSValue value;
	const uint8_t *data;
	uint8_t *owned;
	size_t length;
} AjoVerifyBytes; /* Owns value/owned; otherwise borrows Uint8Array data synchronously. */
typedef struct {
	mbedtls_svc_key_id_t handle;
	int kind;
	uint8_t ed25519[32];
} AjoVerifyKey; /* Owns handle when kind is EC/RSA; contains the raw public key for OKP. */
static int ajo_psa_initialized;

static void ajo_verify_clear(void *pointer, size_t length) {
	volatile uint8_t *bytes = pointer;
	while (length) { bytes[--length] = 0; }
}
static void ajo_verify_bytes_free(JSContext *ctx, AjoVerifyBytes *bytes) {
	free(bytes->owned); JS_FreeValue(ctx, bytes->value); bytes->value = JS_UNDEFINED;
}
static int ajo_base64url_value(unsigned char byte) {
	if (byte >= 'A' && byte <= 'Z') { return byte - 'A'; }
	if (byte >= 'a' && byte <= 'z') { return byte - 'a' + 26; }
	if (byte >= '0' && byte <= '9') { return byte - '0' + 52; }
	return byte == '-' ? 62 : byte == '_' ? 63 : -1;
}
static int ajo_verify_base64url(JSContext *ctx, const char *name, const char *text, size_t size, AjoVerifyBytes *bytes) {
	size_t index, target = 0; unsigned int value = 0; int bits = 0, digit;
	if (size % 4 == 1 || size > (AJO_RSA_MAX_BYTES * 4 + 2) / 3) { goto invalid; }
	bytes->owned = malloc(size * 3 / 4 + 1); if (!bytes->owned) { JS_ThrowOutOfMemory(ctx); return -1; }
	for (index = 0; index < size; index++) {
		digit = ajo_base64url_value((unsigned char)text[index]); if (digit < 0) { goto invalid; }
		value = (value << 6) | (unsigned int)digit; bits += 6;
		if (bits >= 8) { bits -= 8; bytes->owned[target++] = (uint8_t)(value >> bits); value = bits ? value & ((1u << bits) - 1) : 0; }
	}
	if (value) { goto invalid; }
	bytes->data = bytes->owned; bytes->length = target; return 0;
invalid:
	free(bytes->owned); bytes->owned = NULL; JS_ThrowTypeError(ctx, "key.%s must be canonical unpadded base64url", name); return -1;
}
static int ajo_verify_property(JSContext *ctx, JSValueConst key, const char *name, AjoVerifyBytes *bytes) {
	const char *text; size_t length; int result;
	bytes->value = JS_GetPropertyStr(ctx, key, name); bytes->data = NULL; bytes->owned = NULL; bytes->length = 0;
	if (JS_IsException(bytes->value)) { return -1; }
	if (JS_GetTypedArrayType(bytes->value) == JS_TYPED_ARRAY_UINT8) { return 0; }
	if (!JS_IsString(bytes->value)) {
		ajo_verify_bytes_free(ctx, bytes); JS_ThrowTypeError(ctx, "key.%s must be a Uint8Array or base64url string", name); return -1;
	}
	text = JS_ToCStringLen(ctx, &length, bytes->value); if (!text) { return -1; }
	result = ajo_verify_base64url(ctx, name, text, length, bytes); JS_FreeCString(ctx, text); return result;
}
static int ajo_verify_string(JSContext *ctx, JSValueConst key, const char *property, const char *expected) {
	JSValue value = JS_GetPropertyStr(ctx, key, property); const char *text; size_t length, wanted = strlen(expected); int match;
	if (JS_IsException(value)) { return -1; }
	if (!JS_IsString(value)) {
		JS_FreeValue(ctx, value); JS_ThrowTypeError(ctx, "key.%s must be a string", property); return -1;
	}
	text = JS_ToCStringLen(ctx, &length, value); JS_FreeValue(ctx, value);
	if (!text) { return -1; }
	match = length == wanted && !memcmp(text, expected, length); JS_FreeCString(ctx, text); return match;
}
static int ajo_verify_kind(JSContext *ctx, JSValueConst key) {
	JSValue value = JS_GetPropertyStr(ctx, key, "kty"); const char *text; size_t length; int kind = 0, curve;
	if (JS_IsException(value)) { return -1; }
	if (!JS_IsString(value)) { JS_FreeValue(ctx, value); JS_ThrowTypeError(ctx, "key.kty must be a string"); return -1; }
	text = JS_ToCStringLen(ctx, &length, value); JS_FreeValue(ctx, value);
	if (!text) { return -1; }
	if (length == 2 && !memcmp(text, "EC", 2)) { kind = AJO_VERIFY_EC; }
	else if (length == 3 && !memcmp(text, "RSA", 3)) { kind = AJO_VERIFY_RSA; }
	else if (length == 3 && !memcmp(text, "OKP", 3)) { kind = AJO_VERIFY_OKP; }
	JS_FreeCString(ctx, text);
	if (!kind) { JS_ThrowTypeError(ctx, "unsupported key type"); return -1; }
	if (kind == AJO_VERIFY_RSA) { return kind; }
	curve = ajo_verify_string(ctx, key, "crv", kind == AJO_VERIFY_EC ? "P-256" : "Ed25519");
	if (curve < 0) { return -1; }
	if (!curve) { JS_ThrowTypeError(ctx, "unsupported key curve"); return -1; }
	return kind;
}
static int ajo_key_shape(JSContext *ctx, JSValueConst key, uint32_t expected,
	const char *name) {
	JSPropertyEnum *properties = NULL; uint32_t length = 0;
	if (JS_GetOwnPropertyNames(ctx, &properties, &length, key,
		JS_GPN_STRING_MASK | JS_GPN_SYMBOL_MASK) < 0) { return -1; }
	JS_FreePropertyEnum(ctx, properties, length);
	if (length != expected) { JS_ThrowTypeError(ctx, "%s has an unsupported shape", name); return -1; }
	return 0;
}
static int ajo_verify_shape(JSContext *ctx, JSValueConst key, int kind) {
	return ajo_key_shape(ctx, key, kind == AJO_VERIFY_EC ? 4 : 3, "public key");
}
static JSValue ajo_psa_error(JSContext *ctx, const char *message, psa_status_t code) {
	JSValue error = JS_NewError(ctx);
	if (JS_IsException(error) || JS_DefinePropertyValueStr(ctx, error, "message", JS_NewString(ctx, message), JS_PROP_C_W_E) < 0 ||
		JS_DefinePropertyValueStr(ctx, error, "code", JS_NewInt32(ctx, code), JS_PROP_C_W_E) < 0) {
		JS_FreeValue(ctx, error); return JS_EXCEPTION;
	}
	return JS_Throw(ctx, error);
}
static int ajo_psa_initialize(JSContext *ctx) {
	psa_status_t status;
	if (ajo_psa_initialized) { return 0; }
	status = psa_crypto_init();
	if (status != PSA_SUCCESS) { ajo_psa_error(ctx, "PSA crypto initialization failed", status); return -1; }
	ajo_psa_initialized = 1; return 0;
}
static int ajo_der_length(const uint8_t *der, size_t size, size_t *offset, size_t *length) {
	size_t count, value = 0, index; uint8_t first;
	if (*offset >= size) { return 0; }
	first = der[(*offset)++];
	if (!(first & 0x80)) { *length = first; return *length <= size - *offset; }
	count = first & 0x7f;
	if (!count || count > sizeof(size_t) || count > size - *offset || der[*offset] == 0) { return 0; }
	for (index = 0; index < count; index++) {
		if (value > (SIZE_MAX - der[*offset + index]) / 256) { return 0; }
		value = value * 256 + der[*offset + index];
	}
	*offset += count;
	if (value < 128 || value > size - *offset) { return 0; }
	*length = value; return 1;
}
static int ajo_ecdsa_integer(const uint8_t *der, size_t end, size_t *offset, uint8_t output[32]) {
	const uint8_t *number; size_t length, value_length;
	if (*offset >= end || der[(*offset)++] != 0x02 || !ajo_der_length(der, end, offset, &length) || !length) { return 0; }
	number = der + *offset; value_length = length;
	if (number[0] == 0) {
		if (length > 1 && !(number[1] & 0x80)) { return 0; }
		number++; value_length--;
	} else if (number[0] & 0x80) { return 0; }
	if (value_length > 32) { return 0; }
	memset(output, 0, 32); memcpy(output + 32 - value_length, number, value_length); *offset += length; return 1;
}
static int ajo_ecdsa_signature(const uint8_t *der, size_t size, uint8_t raw[64]) {
	size_t offset = 0, length, end;
	if (!size || der[offset++] != 0x30 || !ajo_der_length(der, size, &offset, &length) || length != size - offset) { return 0; }
	end = offset + length;
	return ajo_ecdsa_integer(der, end, &offset, raw) && ajo_ecdsa_integer(der, end, &offset, raw + 32) && offset == end;
}
static size_t ajo_der_length_size(size_t length) { return length < 128 ? 1 : length < 256 ? 2 : 3; }
static size_t ajo_der_write_length(uint8_t *der, size_t length) {
	if (length < 128) { der[0] = (uint8_t)length; return 1; }
	if (length < 256) { der[0] = 0x81; der[1] = (uint8_t)length; return 2; }
	der[0] = 0x82; der[1] = (uint8_t)(length >> 8); der[2] = (uint8_t)length; return 3;
}
static size_t ajo_rsa_der(uint8_t der[AJO_RSA_DER_MAX], const uint8_t *modulus, size_t modulus_length,
	const uint8_t *exponent, size_t exponent_length) {
	size_t modulus_value = modulus_length + !!(modulus[0] & 0x80), exponent_value = exponent_length + !!(exponent[0] & 0x80);
	size_t content = 2 + ajo_der_length_size(modulus_value) + modulus_value + ajo_der_length_size(exponent_value) + exponent_value;
	size_t total = 1 + ajo_der_length_size(content) + content, offset = 0;
	if (total > AJO_RSA_DER_MAX) { return 0; }
	der[offset++] = 0x30; offset += ajo_der_write_length(der + offset, content);
	der[offset++] = 0x02; offset += ajo_der_write_length(der + offset, modulus_value);
	if (modulus_value != modulus_length) { der[offset++] = 0; }
	memcpy(der + offset, modulus, modulus_length); offset += modulus_length;
	der[offset++] = 0x02; offset += ajo_der_write_length(der + offset, exponent_value);
	if (exponent_value != exponent_length) { der[offset++] = 0; }
	memcpy(der + offset, exponent, exponent_length); return offset + exponent_length;
}
static int ajo_verify_key_import(JSContext *ctx, JSValueConst value, AjoVerifyKey *key) {
	AjoVerifyBytes first = { JS_UNDEFINED, NULL, NULL, 0 }, second = { JS_UNDEFINED, NULL, NULL, 0 };
	psa_key_attributes_t attributes = PSA_KEY_ATTRIBUTES_INIT; psa_status_t status; uint8_t data[AJO_RSA_DER_MAX];
	psa_key_type_t type; psa_algorithm_t algorithm; JSValue secret; size_t bits, length; int kind, result = -1;
	memset(key, 0, sizeof(*key)); secret = JS_GetPropertyStr(ctx, value, "d");
	if (JS_IsException(secret)) { return -1; }
	if (!JS_IsUndefined(secret)) { JS_FreeValue(ctx, secret); JS_ThrowTypeError(ctx, "private key material is not accepted"); return -1; }
	JS_FreeValue(ctx, secret); kind = ajo_verify_kind(ctx, value); if (kind < 0 || ajo_verify_shape(ctx, value, kind) < 0) { return -1; }
	if (ajo_verify_property(ctx, value, kind == AJO_VERIFY_RSA ? "n" : "x", &first) < 0 ||
		(kind != AJO_VERIFY_OKP && ajo_verify_property(ctx, value, kind == AJO_VERIFY_EC ? "y" : "e", &second) < 0)) { goto done; }
	if (!first.data) { first.data = JS_GetUint8Array(ctx, &first.length, first.value); } if (!first.data && JS_HasException(ctx)) { goto done; }
	if (kind == AJO_VERIFY_OKP) {
		if (first.length != 32) { JS_ThrowTypeError(ctx, "Ed25519 public key must be 32 bytes"); goto done; }
		if (!ajo_ed25519_public_key_valid(first.data)) {
			JS_ThrowTypeError(ctx, "Ed25519 public key is invalid or has small order"); goto done;
		}
		memcpy(key->ed25519, first.data, sizeof(key->ed25519)); key->kind = kind; result = 0; goto done;
	}
	if (!second.data) { second.data = JS_GetUint8Array(ctx, &second.length, second.value); } if (!second.data && JS_HasException(ctx)) { goto done; }
	if (kind == AJO_VERIFY_EC) {
		if (first.length != 32 || second.length != 32) { JS_ThrowTypeError(ctx, "EC P-256 coordinates must be 32 bytes"); goto done; }
		data[0] = 0x04; memcpy(data + 1, first.data, 32); memcpy(data + 33, second.data, 32); length = 65;
		type = PSA_KEY_TYPE_ECC_PUBLIC_KEY(PSA_ECC_FAMILY_SECP_R1); bits = 256; algorithm = PSA_ALG_ECDSA(PSA_ALG_SHA_256);
	} else {
		if (first.length < 256 || (first.length == 256 && !(first.data[0] & 0x80))) { JS_ThrowTypeError(ctx, "RSA modulus too small"); goto done; }
		if (first.length > AJO_RSA_MAX_BYTES || !second.length || second.length > AJO_RSA_MAX_BYTES || first.data[0] == 0 || second.data[0] == 0) { JS_ThrowTypeError(ctx, "RSA public key is malformed"); goto done; }
		/* Validate the key at our own boundary, never trusting the linked
		   library: an even modulus is not an RSA modulus, and the exponent
		   must be an odd integer of at least 3 (e=1 is the identity). */
		if (!(first.data[first.length - 1] & 1)) { JS_ThrowTypeError(ctx, "RSA modulus must be odd"); goto done; }
		if (second.length > 4) { JS_ThrowTypeError(ctx, "RSA exponent is too large"); goto done; }
		if (!(second.data[second.length - 1] & 1)) { JS_ThrowTypeError(ctx, "RSA exponent must be odd"); goto done; }
		{ uint32_t exponent = 0; size_t byte; for (byte = 0; byte < second.length; byte++) { exponent = (exponent << 8) | second.data[byte]; } if (exponent < 3) { JS_ThrowTypeError(ctx, "RSA exponent is too small"); goto done; } }
		length = ajo_rsa_der(data, first.data, first.length, second.data, second.length);
		if (!length) { JS_ThrowTypeError(ctx, "RSA public key is too large"); goto done; }
		type = PSA_KEY_TYPE_RSA_PUBLIC_KEY; bits = 0; algorithm = PSA_ALG_RSA_PKCS1V15_SIGN(PSA_ALG_SHA_256);
	}
	if (ajo_psa_initialize(ctx) < 0) { goto done; }
	psa_set_key_type(&attributes, type); psa_set_key_bits(&attributes, bits); psa_set_key_algorithm(&attributes, algorithm);
	psa_set_key_usage_flags(&attributes, PSA_KEY_USAGE_VERIFY_MESSAGE);
	status = psa_import_key(&attributes, data, length, &key->handle); psa_reset_key_attributes(&attributes);
	if (status != PSA_SUCCESS) {
		if (status == PSA_ERROR_INVALID_ARGUMENT || status == PSA_ERROR_DATA_INVALID) { JS_ThrowTypeError(ctx, "public key is invalid"); }
		else { ajo_psa_error(ctx, "PSA public key import failed", status); }
		goto done;
	}
	key->kind = kind; result = 0;
done:
	ajo_verify_bytes_free(ctx, &second); ajo_verify_bytes_free(ctx, &first); return result;
}
static int ajo_verify_key_destroy(JSContext *ctx, AjoVerifyKey *key) {
	psa_status_t status = key->kind == AJO_VERIFY_OKP ? PSA_SUCCESS : psa_destroy_key(key->handle);
	memset(key, 0, sizeof(*key));
	if (status != PSA_SUCCESS) { ajo_psa_error(ctx, "PSA public key destruction failed", status); return -1; }
	return 0;
}
static JSValue ajo_psa_verify(JSContext *ctx, AjoVerifyKey *key, psa_algorithm_t algorithm,
	const uint8_t *data, size_t data_length, const uint8_t *signature, size_t signature_length) {
	psa_status_t status = psa_verify_message(key->handle, algorithm, data, data_length, signature, signature_length);
	if (ajo_verify_key_destroy(ctx, key) < 0) { return JS_EXCEPTION; }
	if (status == PSA_SUCCESS || status == PSA_ERROR_INVALID_SIGNATURE) { return JS_NewBool(ctx, status == PSA_SUCCESS); }
	return ajo_psa_error(ctx, "PSA signature verification failed", status);
}
JSValue ajo_validate_public_key(JSContext *ctx, JSValueConst this_value, int argc, JSValueConst *argv) {
	AjoVerifyKey key; (void)this_value;
	if (argc != 1 || !JS_IsObject(argv[0]) || JS_IsArray(argv[0]) || JS_IsFunction(ctx, argv[0]) || JS_IsProxy(argv[0])) { return JS_ThrowTypeError(ctx, "validatePublicKey requires a plain key object"); }
	if (ajo_verify_key_import(ctx, argv[0], &key) < 0) { return JS_EXCEPTION; }
	if (ajo_verify_key_destroy(ctx, &key) < 0) { return JS_EXCEPTION; }
	return JS_TRUE;
}
JSValue ajo_verify_signature(JSContext *ctx, JSValueConst this_value, int argc, JSValueConst *argv) {
	AjoVerifyKey key; const uint8_t *data, *signature; size_t data_length, signature_length; uint8_t raw[64]; int verified;
	(void)this_value;
	if (argc != 3 || !JS_IsObject(argv[0]) || JS_IsArray(argv[0]) || JS_IsFunction(ctx, argv[0]) || JS_IsProxy(argv[0])) {
		return JS_ThrowTypeError(ctx, "verify requires a plain key object, data, and signature");
	}
	if (JS_GetTypedArrayType(argv[1]) != JS_TYPED_ARRAY_UINT8 || JS_GetTypedArrayType(argv[2]) != JS_TYPED_ARRAY_UINT8) {
		return JS_ThrowTypeError(ctx, "data and signature must be Uint8Arrays");
	}
	/* Import first: reading argv[0]'s properties can run JS getters that
	   detach argv[1]/argv[2]. Extract their storage afterward so a pointer
	   captured here cannot dangle past a mid-import ArrayBuffer.transfer(). */
	if (ajo_verify_key_import(ctx, argv[0], &key) < 0) { return JS_EXCEPTION; }
	data = JS_GetUint8Array(ctx, &data_length, argv[1]); signature = JS_GetUint8Array(ctx, &signature_length, argv[2]);
	if (JS_HasException(ctx) || (!data && data_length) || (!signature && signature_length)) {
		int failed = JS_HasException(ctx); ajo_verify_key_destroy(ctx, &key);
		return failed ? JS_EXCEPTION : JS_ThrowInternalError(ctx, "typed array storage is unavailable");
	}
	if (key.kind == AJO_VERIFY_OKP) {
		if (data_length > AJO_SIGN_MESSAGE_LIMIT) { ajo_verify_key_destroy(ctx, &key); return JS_ThrowRangeError(ctx, "verify message exceeds 8388608 bytes"); }
		if (signature_length != 64) { verified = 0; }
		else { verified = ajo_ed25519_verify(key.ed25519, data, data_length, signature); }
		if (ajo_verify_key_destroy(ctx, &key) < 0) { return JS_EXCEPTION; }
		return verified < 0 ? JS_ThrowInternalError(ctx, "Ed25519 verification failed internally") : JS_NewBool(ctx, verified);
	}
	if (key.kind == AJO_VERIFY_EC) {
		if (!ajo_ecdsa_signature(signature, signature_length, raw)) {
			if (ajo_verify_key_destroy(ctx, &key) < 0) { return JS_EXCEPTION; }
			return JS_FALSE;
		}
		return ajo_psa_verify(ctx, &key, PSA_ALG_ECDSA(PSA_ALG_SHA_256), data, data_length, raw, sizeof(raw));
	}
	return ajo_psa_verify(ctx, &key, PSA_ALG_RSA_PKCS1V15_SIGN(PSA_ALG_SHA_256), data, data_length, signature, signature_length);
}

static int ajo_key_set(JSContext *ctx, JSValueConst object, const char *name,
	JSValue value) {
	return JS_DefinePropertyValueStr(ctx, object, name, value, JS_PROP_C_W_E);
} /* Consumes value. */

static JSValue ajo_ed25519_key(JSContext *ctx, const uint8_t public_key[32],
	const uint8_t *seed) {
	JSValue key = JS_NewObject(ctx);
	if (JS_IsException(key) ||
		ajo_key_set(ctx, key, "kty", JS_NewString(ctx, "OKP")) < 0 ||
		ajo_key_set(ctx, key, "crv", JS_NewString(ctx, "Ed25519")) < 0 ||
		ajo_key_set(ctx, key, "x", JS_NewUint8ArrayCopy(ctx, public_key, 32)) < 0 ||
		(seed && ajo_key_set(ctx, key, "d", JS_NewUint8ArrayCopy(ctx, seed, 32)) < 0)) {
		JS_FreeValue(ctx, key); return JS_EXCEPTION;
	}
	return key;
}

/* Borrows argv and returns a pair owning independent public/private JWK values. */
JSValue ajo_generate_key_pair(JSContext *ctx, JSValueConst this_value, int argc,
	JSValueConst *argv) {
	uint8_t public_key[32], seed[32]; JSValue pair, public_value = JS_UNDEFINED;
	JSValue private_value = JS_UNDEFINED; (void)this_value; (void)argv;
	if (argc) { return JS_ThrowTypeError(ctx, "generateKeyPair takes no arguments"); }
	if (ajo_ed25519_keypair(public_key, seed) < 0) {
		return JS_ThrowInternalError(ctx, "Ed25519 key generation failed");
	}
	pair = JS_NewObject(ctx); public_value = ajo_ed25519_key(ctx, public_key, NULL);
	private_value = ajo_ed25519_key(ctx, public_key, seed);
	ajo_verify_clear(seed, sizeof(seed)); ajo_verify_clear(public_key, sizeof(public_key));
	if (JS_IsException(pair) || JS_IsException(public_value) || JS_IsException(private_value)) { goto failed; }
	if (ajo_key_set(ctx, pair, "publicKey", public_value) < 0) {
		public_value = JS_UNDEFINED; goto failed;
	}
	public_value = JS_UNDEFINED;
	if (ajo_key_set(ctx, pair, "privateKey", private_value) < 0) {
		private_value = JS_UNDEFINED; goto failed;
	}
	private_value = JS_UNDEFINED; return pair;
failed:
	JS_FreeValue(ctx, public_value); JS_FreeValue(ctx, private_value);
	JS_FreeValue(ctx, pair); return JS_EXCEPTION;
}

/* Borrows key/message JSValues; decoded private bytes and expanded secrets die here. */
JSValue ajo_sign_message(JSContext *ctx, JSValueConst this_value, int argc,
	JSValueConst *argv) {
	AjoVerifyBytes public_key = {JS_UNDEFINED, NULL, NULL, 0};
	AjoVerifyBytes seed = {JS_UNDEFINED, NULL, NULL, 0};
	const uint8_t *message; size_t message_length; uint8_t signature[64];
	JSValue result = JS_EXCEPTION; int kind, code; (void)this_value;
	if (argc != 2 || !JS_IsObject(argv[0]) || JS_IsArray(argv[0]) ||
		JS_IsFunction(ctx, argv[0]) || JS_IsProxy(argv[0]) ||
		JS_GetTypedArrayType(argv[1]) != JS_TYPED_ARRAY_UINT8) {
		return JS_ThrowTypeError(ctx, "sign requires a plain private key object and Uint8Array message");
	}
	kind = ajo_verify_kind(ctx, argv[0]);
	if (kind < 0) { return JS_EXCEPTION; }
	if (kind != AJO_VERIFY_OKP) { return JS_ThrowTypeError(ctx, "sign requires an Ed25519 private key"); }
	if (ajo_key_shape(ctx, argv[0], 4, "private key") < 0 ||
		ajo_verify_property(ctx, argv[0], "x", &public_key) < 0 ||
		ajo_verify_property(ctx, argv[0], "d", &seed) < 0) { goto done; }
	if (!public_key.data) { public_key.data = JS_GetUint8Array(ctx, &public_key.length, public_key.value); }
	if (!seed.data) { seed.data = JS_GetUint8Array(ctx, &seed.length, seed.value); }
	if ((!public_key.data || !seed.data) && JS_HasException(ctx)) { goto done; }
	if (public_key.length != 32 || seed.length != 32) {
		JS_ThrowTypeError(ctx, "Ed25519 private key components must be 32 bytes"); goto done;
	}
	message = JS_GetUint8Array(ctx, &message_length, argv[1]);
	if (!message && JS_HasException(ctx)) { goto done; }
	if (message_length > AJO_SIGN_MESSAGE_LIMIT) {
		JS_ThrowRangeError(ctx, "sign message exceeds 8388608 bytes"); goto done;
	}
	code = ajo_ed25519_sign(seed.data, public_key.data, message, message_length, signature);
	if (code == -2) { JS_ThrowTypeError(ctx, "private key public component does not match its seed"); goto done; }
	if (code < 0) { JS_ThrowInternalError(ctx, "Ed25519 signing failed internally"); goto done; }
	result = JS_NewUint8ArrayCopy(ctx, signature, sizeof(signature));
done:
	ajo_verify_clear(signature, sizeof(signature));
	if (seed.owned) { ajo_verify_clear(seed.owned, seed.length); }
	ajo_verify_bytes_free(ctx, &seed); ajo_verify_bytes_free(ctx, &public_key); return result;
}
