#include <stdint.h>
#include <string.h>
#include <psa/crypto.h>
#include "quickjs.h"
#include "ed25519.h"
#include "runtime_modules.h"

#define AJO_VERIFY_EC 1
#define AJO_VERIFY_RSA 2
#define AJO_VERIFY_OKP 3
#define AJO_RSA_MAX_BYTES 512
#define AJO_RSA_DER_MAX 1040

typedef struct {
	JSValue value;
	const uint8_t *data;
	size_t length;
} AjoVerifyBytes; /* Owns value; borrows its Uint8Array data synchronously. */
static int ajo_psa_initialized;

static void ajo_verify_bytes_free(JSContext *ctx, AjoVerifyBytes *bytes) {
	JS_FreeValue(ctx, bytes->value); bytes->value = JS_UNDEFINED;
}
static int ajo_verify_property(JSContext *ctx, JSValueConst key, const char *name, AjoVerifyBytes *bytes) {
	bytes->value = JS_GetPropertyStr(ctx, key, name); bytes->data = NULL; bytes->length = 0;
	if (JS_IsException(bytes->value)) { return -1; }
	if (JS_GetTypedArrayType(bytes->value) != JS_TYPED_ARRAY_UINT8) {
		ajo_verify_bytes_free(ctx, bytes); JS_ThrowTypeError(ctx, "key.%s must be a Uint8Array", name); return -1;
	}
	return 0;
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
static JSValue ajo_psa_verify(JSContext *ctx, psa_key_type_t type, size_t bits, psa_algorithm_t algorithm,
	const uint8_t *key_data, size_t key_length, const uint8_t *data, size_t data_length,
	const uint8_t *signature, size_t signature_length) {
	psa_key_attributes_t attributes = PSA_KEY_ATTRIBUTES_INIT; mbedtls_svc_key_id_t key; psa_status_t status, destroyed;
	psa_set_key_type(&attributes, type); psa_set_key_bits(&attributes, bits);
	psa_set_key_algorithm(&attributes, algorithm); psa_set_key_usage_flags(&attributes, PSA_KEY_USAGE_VERIFY_MESSAGE);
	status = psa_import_key(&attributes, key_data, key_length, &key); psa_reset_key_attributes(&attributes);
	if (status != PSA_SUCCESS) {
		if (status == PSA_ERROR_INVALID_ARGUMENT) { return JS_ThrowTypeError(ctx, "public key is invalid"); }
		return ajo_psa_error(ctx, "PSA public key import failed", status);
	}
	status = psa_verify_message(key, algorithm, data, data_length, signature, signature_length);
	destroyed = psa_destroy_key(key);
	if (destroyed != PSA_SUCCESS) { return ajo_psa_error(ctx, "PSA public key destruction failed", destroyed); }
	if (status == PSA_SUCCESS || status == PSA_ERROR_INVALID_SIGNATURE) { return JS_NewBool(ctx, status == PSA_SUCCESS); }
	return ajo_psa_error(ctx, "PSA signature verification failed", status);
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
JSValue ajo_verify_signature(JSContext *ctx, JSValueConst this_value, int argc, JSValueConst *argv) {
	AjoVerifyBytes first = { JS_UNDEFINED, NULL, 0 }, second = { JS_UNDEFINED, NULL, 0 };
	const uint8_t *data, *signature; size_t data_length, signature_length, key_length;
	uint8_t key_data[AJO_RSA_DER_MAX], raw[64]; JSValue result = JS_EXCEPTION; int kind, verified;
	(void)this_value;
	if (argc != 3 || !JS_IsObject(argv[0]) || JS_IsArray(argv[0])) {
		return JS_ThrowTypeError(ctx, "verify requires a plain key object, data, and signature");
	}
	if (JS_GetTypedArrayType(argv[1]) != JS_TYPED_ARRAY_UINT8 || JS_GetTypedArrayType(argv[2]) != JS_TYPED_ARRAY_UINT8) {
		return JS_ThrowTypeError(ctx, "data and signature must be Uint8Arrays");
	}
	kind = ajo_verify_kind(ctx, argv[0]);
	if (kind < 0) { return JS_EXCEPTION; }
	if (ajo_verify_property(ctx, argv[0], kind == AJO_VERIFY_RSA ? "n" : "x", &first) < 0 ||
		(kind != AJO_VERIFY_OKP && ajo_verify_property(ctx, argv[0], kind == AJO_VERIFY_EC ? "y" : "e", &second) < 0)) { goto done; }
	first.data = JS_GetUint8Array(ctx, &first.length, first.value);
	data = JS_GetUint8Array(ctx, &data_length, argv[1]); signature = JS_GetUint8Array(ctx, &signature_length, argv[2]);
	if (!first.data || !data || !signature) { goto done; }
	if (kind == AJO_VERIFY_OKP) {
		if (first.length != 32) { result = JS_ThrowTypeError(ctx, "Ed25519 public key must be 32 bytes"); goto done; }
		if (signature_length != 64) { result = JS_FALSE; goto done; }
		verified = ajo_ed25519_verify(first.data, data, data_length, signature);
		result = verified < 0 ? JS_ThrowInternalError(ctx, "Ed25519 verification failed internally") : JS_NewBool(ctx, verified);
		goto done;
	}
	second.data = JS_GetUint8Array(ctx, &second.length, second.value);
	if (!second.data) { goto done; }
	if (kind == AJO_VERIFY_EC) {
		if (first.length != 32 || second.length != 32) { result = JS_ThrowTypeError(ctx, "EC P-256 coordinates must be 32 bytes"); goto done; }
		if (!ajo_ecdsa_signature(signature, signature_length, raw)) { result = JS_FALSE; goto done; }
		key_data[0] = 0x04; memcpy(key_data + 1, first.data, 32); memcpy(key_data + 33, second.data, 32); key_length = 65;
		if (ajo_psa_initialize(ctx) < 0) { goto done; }
		result = ajo_psa_verify(ctx, PSA_KEY_TYPE_ECC_PUBLIC_KEY(PSA_ECC_FAMILY_SECP_R1), 256,
			PSA_ALG_ECDSA(PSA_ALG_SHA_256), key_data, key_length, data, data_length, raw, sizeof(raw));
	} else {
		if (first.length < 256 || (first.length == 256 && !(first.data[0] & 0x80))) { result = JS_ThrowTypeError(ctx, "RSA modulus too small"); goto done; }
		if (first.length > AJO_RSA_MAX_BYTES || !second.length || second.length > AJO_RSA_MAX_BYTES || first.data[0] == 0 || second.data[0] == 0) {
			result = JS_ThrowTypeError(ctx, "RSA public key is malformed"); goto done;
		}
		key_length = ajo_rsa_der(key_data, first.data, first.length, second.data, second.length);
		if (!key_length) { result = JS_ThrowTypeError(ctx, "RSA public key is too large"); goto done; }
		if (ajo_psa_initialize(ctx) < 0) { goto done; }
		result = ajo_psa_verify(ctx, PSA_KEY_TYPE_RSA_PUBLIC_KEY, 0, PSA_ALG_RSA_PKCS1V15_SIGN(PSA_ALG_SHA_256),
			key_data, key_length, data, data_length, signature, signature_length);
	}
done:
	ajo_verify_bytes_free(ctx, &second); ajo_verify_bytes_free(ctx, &first); return result;
}
