#define _GNU_SOURCE 1
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include <psa/crypto.h>
#include "artifact.h"
#include "modules.h"

#define AJO_AGE_CHUNK_BYTES 65536
#define AJO_AGE_TAG_BYTES 16
#define AJO_AGE_FILE_KEY_BYTES 16
#define AJO_AGE_KEY_BYTES 32
#define AJO_AGE_NONCE_BYTES 16
#define AJO_AGE_AEAD_NONCE_BYTES 12
#define AJO_AGE_RECIPIENT_BYTES 32

static const char ajo_age_base64_alphabet[] =
	"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
static const char ajo_age_bech32_alphabet[] =
	"qpzry9x8gf2tvdw0s3jn54khce6mua7l";
static int ajo_age_tested;

static void ajo_age_stream_nonce(uint8_t nonce[AJO_AGE_AEAD_NONCE_BYTES],
	uint64_t counter, int final);

static void ajo_age_clear(void *pointer, size_t length) {
	volatile uint8_t *bytes = pointer;
	while (length) { bytes[--length] = 0; }
}

static int ajo_age_error(JSContext *ctx, const char *operation,
	psa_status_t status) {
	JS_ThrowInternalError(ctx, "%s failed with PSA status %d", operation,
		(int)status); return -1;
}

static int ajo_age_base64(const uint8_t *input, size_t length, char *output,
	size_t capacity) {
	size_t index = 0, target = 0; uint32_t value;
	if (capacity < (length * 4 + 2) / 3 + 1) { return -1; }
	while (length - index >= 3) {
		value = ((uint32_t)input[index] << 16) |
			((uint32_t)input[index + 1] << 8) | input[index + 2];
		output[target++] = ajo_age_base64_alphabet[(value >> 18) & 63];
		output[target++] = ajo_age_base64_alphabet[(value >> 12) & 63];
		output[target++] = ajo_age_base64_alphabet[(value >> 6) & 63];
		output[target++] = ajo_age_base64_alphabet[value & 63]; index += 3;
	}
	if (index < length) {
		value = (uint32_t)input[index] << 16;
		if (index + 1 < length) { value |= (uint32_t)input[index + 1] << 8; }
		output[target++] = ajo_age_base64_alphabet[(value >> 18) & 63];
		output[target++] = ajo_age_base64_alphabet[(value >> 12) & 63];
		if (index + 1 < length) { output[target++] = ajo_age_base64_alphabet[(value >> 6) & 63]; }
	}
	output[target] = 0; return (int)target;
}

static uint32_t ajo_age_bech32_step(uint32_t checksum) {
	uint32_t high = checksum >> 25; checksum = (checksum & 0x1ffffffU) << 5;
	if (high & 1U) { checksum ^= 0x3b6a57b2U; }
	if (high & 2U) { checksum ^= 0x26508e6dU; }
	if (high & 4U) { checksum ^= 0x1ea119faU; }
	if (high & 8U) { checksum ^= 0x3d4233ddU; }
	if (high & 16U) { checksum ^= 0x2a1462b3U; }
	return checksum;
}

static unsigned char ajo_age_lower(unsigned char byte) {
	return byte >= 'A' && byte <= 'Z' ? (unsigned char)(byte + 32) : byte;
}

static int ajo_age_bech32_value(unsigned char byte) {
	const char *found = strchr(ajo_age_bech32_alphabet, ajo_age_lower(byte));
	return found ? (int)(found - ajo_age_bech32_alphabet) : -1;
}

static int ajo_age_recipient(const char *encoded,
	uint8_t recipient[AJO_AGE_RECIPIENT_BYTES]) {
	size_t length = strlen(encoded), index, output = 0; uint32_t checksum = 1, accumulator = 0;
	int bits = 0, value, lower = 0, upper = 0;
	if (length != 62 || ajo_age_lower((unsigned char)encoded[0]) != 'a' ||
		ajo_age_lower((unsigned char)encoded[1]) != 'g' ||
		ajo_age_lower((unsigned char)encoded[2]) != 'e' || encoded[3] != '1') { return -1; }
	for (index = 0; index < length; index++) {
		unsigned char byte = (unsigned char)encoded[index];
		if (byte >= 'a' && byte <= 'z') { lower = 1; }
		if (byte >= 'A' && byte <= 'Z') { upper = 1; }
	}
	if (lower && upper) { return -1; }
	for (index = 0; index < 3; index++) {
		checksum = ajo_age_bech32_step(checksum) ^ (ajo_age_lower((unsigned char)encoded[index]) >> 5);
	}
	checksum = ajo_age_bech32_step(checksum);
	for (index = 0; index < 3; index++) {
		checksum = ajo_age_bech32_step(checksum) ^ (ajo_age_lower((unsigned char)encoded[index]) & 31U);
	}
	for (index = 4; index < length; index++) {
		value = ajo_age_bech32_value((unsigned char)encoded[index]);
		if (value < 0) { return -1; }
		checksum = ajo_age_bech32_step(checksum) ^ (uint32_t)value;
		if (index >= length - 6) { continue; }
		accumulator = (accumulator << 5) | (uint32_t)value; bits += 5;
		if (bits >= 8) {
			bits -= 8;
			if (output >= AJO_AGE_RECIPIENT_BYTES) { return -1; }
			recipient[output++] = (uint8_t)(accumulator >> bits);
			accumulator &= ((uint32_t)1 << bits) - 1;
		}
	}
	if (checksum != 1 || output != AJO_AGE_RECIPIENT_BYTES || bits >= 5 ||
		(accumulator << (8 - bits)) != 0) {
		ajo_age_clear(recipient, AJO_AGE_RECIPIENT_BYTES); return -1;
	}
	return 0;
}

static int ajo_age_hkdf(JSContext *ctx, const uint8_t *secret,
	size_t secret_length, const uint8_t *salt, size_t salt_length,
	const uint8_t *info, size_t info_length, uint8_t *output,
	size_t output_length) {
	psa_key_derivation_operation_t operation = PSA_KEY_DERIVATION_OPERATION_INIT;
	psa_status_t status = psa_key_derivation_setup(&operation,
		PSA_ALG_HKDF(PSA_ALG_SHA_256));
	if (status == PSA_SUCCESS) { status = psa_key_derivation_input_bytes(&operation,
		PSA_KEY_DERIVATION_INPUT_SALT, salt, salt_length); }
	if (status == PSA_SUCCESS) { status = psa_key_derivation_input_bytes(&operation,
		PSA_KEY_DERIVATION_INPUT_SECRET, secret, secret_length); }
	if (status == PSA_SUCCESS) { status = psa_key_derivation_input_bytes(&operation,
		PSA_KEY_DERIVATION_INPUT_INFO, info, info_length); }
	if (status == PSA_SUCCESS) { status = psa_key_derivation_output_bytes(&operation,
		output, output_length); }
	if (psa_key_derivation_abort(&operation) != PSA_SUCCESS && status == PSA_SUCCESS) {
		status = PSA_ERROR_GENERIC_ERROR;
	}
	return status == PSA_SUCCESS ? 0 : ajo_age_error(ctx, "age HKDF-SHA-256", status);
}

static int ajo_age_aead(JSContext *ctx, const uint8_t key[AJO_AGE_KEY_BYTES],
	const uint8_t nonce[AJO_AGE_AEAD_NONCE_BYTES], const uint8_t *additional,
	size_t additional_length, const uint8_t *input, size_t input_length,
	uint8_t *output, size_t capacity, size_t *output_length) {
	psa_key_attributes_t attributes = PSA_KEY_ATTRIBUTES_INIT;
	psa_key_id_t handle = MBEDTLS_SVC_KEY_ID_INIT; psa_status_t status;
	psa_set_key_type(&attributes, PSA_KEY_TYPE_CHACHA20);
	psa_set_key_bits(&attributes, 256); psa_set_key_usage_flags(&attributes, PSA_KEY_USAGE_ENCRYPT);
	psa_set_key_algorithm(&attributes, PSA_ALG_CHACHA20_POLY1305);
	status = psa_import_key(&attributes, key, AJO_AGE_KEY_BYTES, &handle);
	psa_reset_key_attributes(&attributes);
	if (status == PSA_SUCCESS) { status = psa_aead_encrypt(handle,
		PSA_ALG_CHACHA20_POLY1305, nonce, AJO_AGE_AEAD_NONCE_BYTES,
		additional, additional_length, input, input_length, output, capacity, output_length); }
	if (!mbedtls_svc_key_id_is_null(handle) && psa_destroy_key(handle) != PSA_SUCCESS &&
		status == PSA_SUCCESS) { status = PSA_ERROR_GENERIC_ERROR; }
	return status == PSA_SUCCESS ? 0 : ajo_age_error(ctx, "age ChaCha20-Poly1305", status);
}

static int ajo_age_hmac(JSContext *ctx, const uint8_t key[AJO_AGE_KEY_BYTES],
	const uint8_t *input, size_t input_length, uint8_t output[AJO_AGE_KEY_BYTES]) {
	psa_key_attributes_t attributes = PSA_KEY_ATTRIBUTES_INIT;
	psa_key_id_t handle = MBEDTLS_SVC_KEY_ID_INIT; psa_status_t status; size_t length = 0;
	psa_set_key_type(&attributes, PSA_KEY_TYPE_HMAC); psa_set_key_bits(&attributes, 256);
	psa_set_key_usage_flags(&attributes, PSA_KEY_USAGE_SIGN_MESSAGE);
	psa_set_key_algorithm(&attributes, PSA_ALG_HMAC(PSA_ALG_SHA_256));
	status = psa_import_key(&attributes, key, AJO_AGE_KEY_BYTES, &handle);
	psa_reset_key_attributes(&attributes);
	if (status == PSA_SUCCESS) { status = psa_mac_compute(handle,
		PSA_ALG_HMAC(PSA_ALG_SHA_256), input, input_length, output,
		AJO_AGE_KEY_BYTES, &length); }
	if (!mbedtls_svc_key_id_is_null(handle) && psa_destroy_key(handle) != PSA_SUCCESS &&
		status == PSA_SUCCESS) { status = PSA_ERROR_GENERIC_ERROR; }
	if (status == PSA_SUCCESS && length != AJO_AGE_KEY_BYTES) { status = PSA_ERROR_GENERIC_ERROR; }
	return status == PSA_SUCCESS ? 0 : ajo_age_error(ctx, "age HMAC-SHA-256", status);
}

static int ajo_age_ephemeral(JSContext *ctx,
	const uint8_t recipient[AJO_AGE_RECIPIENT_BYTES],
	uint8_t share[AJO_AGE_RECIPIENT_BYTES], uint8_t shared[AJO_AGE_KEY_BYTES]) {
	psa_key_attributes_t attributes = PSA_KEY_ATTRIBUTES_INIT;
	psa_key_id_t handle = MBEDTLS_SVC_KEY_ID_INIT; psa_status_t status;
	size_t share_length = 0, shared_length = 0;
	psa_set_key_type(&attributes, PSA_KEY_TYPE_ECC_KEY_PAIR(PSA_ECC_FAMILY_MONTGOMERY));
	psa_set_key_bits(&attributes, 255);
	psa_set_key_usage_flags(&attributes, PSA_KEY_USAGE_DERIVE | PSA_KEY_USAGE_EXPORT);
	psa_set_key_algorithm(&attributes, PSA_ALG_ECDH);
	status = psa_generate_key(&attributes, &handle); psa_reset_key_attributes(&attributes);
	if (status == PSA_SUCCESS) { status = psa_export_public_key(handle, share,
		AJO_AGE_RECIPIENT_BYTES, &share_length); }
	if (status == PSA_SUCCESS) { status = psa_raw_key_agreement(PSA_ALG_ECDH,
		handle, recipient, AJO_AGE_RECIPIENT_BYTES, shared, AJO_AGE_KEY_BYTES,
		&shared_length); }
	/* X25519 does not reject low-order recipients; an all-zero shared secret
	   means the recipient contributed no entropy. Refuse rather than encrypt. */
	if (status == PSA_SUCCESS) {
		uint8_t combined = 0; size_t index;
		for (index = 0; index < AJO_AGE_KEY_BYTES; index++) { combined |= shared[index]; }
		if (!combined) { status = PSA_ERROR_INVALID_ARGUMENT; }
	}
	if (!mbedtls_svc_key_id_is_null(handle) && psa_destroy_key(handle) != PSA_SUCCESS &&
		status == PSA_SUCCESS) { status = PSA_ERROR_GENERIC_ERROR; }
	if (status == PSA_SUCCESS && (share_length != AJO_AGE_RECIPIENT_BYTES ||
		shared_length != AJO_AGE_KEY_BYTES)) { status = PSA_ERROR_GENERIC_ERROR; }
	return status == PSA_SUCCESS ? 0 : ajo_age_error(ctx, "age X25519", status);
}

static int ajo_age_hex(const char *text, uint8_t *output, size_t length) {
	size_t index; unsigned int high, low;
	if (strlen(text) != length * 2) { return -1; }
	for (index = 0; index < length; index++) {
		high = (unsigned char)text[index * 2]; low = (unsigned char)text[index * 2 + 1];
		high = high >= '0' && high <= '9' ? high - '0' :
			high >= 'a' && high <= 'f' ? high - 'a' + 10 : 16;
		low = low >= '0' && low <= '9' ? low - '0' :
			low >= 'a' && low <= 'f' ? low - 'a' + 10 : 16;
		if (high > 15 || low > 15) { return -1; }
		output[index] = (uint8_t)((high << 4) | low);
	}
	return 0;
}

static int ajo_age_x25519_test(void) {
	static const char private_hex[] = "77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a";
	static const char peer_hex[] = "de9edb7d7b7dc1b4d35b61c2ece435373f8343c85b78674dadfc7e146f882b4f";
	static const char expected_hex[] = "4a5d9d5ba4ce2de1728e3bf480350f25e07e21c947d19e3376f09b3c1e161742";
	psa_key_attributes_t attributes = PSA_KEY_ATTRIBUTES_INIT;
	psa_key_id_t handle = MBEDTLS_SVC_KEY_ID_INIT; uint8_t private_key[32], peer[32], shared[32], expected[32];
	size_t length = 0; psa_status_t status = PSA_ERROR_GENERIC_ERROR; int result = -1;
	if (ajo_age_hex(private_hex, private_key, sizeof(private_key)) < 0 ||
		ajo_age_hex(peer_hex, peer, sizeof(peer)) < 0 ||
		ajo_age_hex(expected_hex, expected, sizeof(expected)) < 0) { goto done; }
	psa_set_key_type(&attributes, PSA_KEY_TYPE_ECC_KEY_PAIR(PSA_ECC_FAMILY_MONTGOMERY));
	psa_set_key_bits(&attributes, 255); psa_set_key_usage_flags(&attributes, PSA_KEY_USAGE_DERIVE);
	psa_set_key_algorithm(&attributes, PSA_ALG_ECDH);
	status = psa_import_key(&attributes, private_key, sizeof(private_key), &handle);
	psa_reset_key_attributes(&attributes);
	if (status == PSA_SUCCESS) { status = psa_raw_key_agreement(PSA_ALG_ECDH,
		handle, peer, sizeof(peer), shared, sizeof(shared), &length); }
	if (!mbedtls_svc_key_id_is_null(handle) && psa_destroy_key(handle) != PSA_SUCCESS &&
		status == PSA_SUCCESS) { status = PSA_ERROR_GENERIC_ERROR; }
	result = status == PSA_SUCCESS && length == sizeof(shared) &&
		!memcmp(shared, expected, sizeof(shared)) ? 0 : -1;
done:
	ajo_age_clear(private_key, sizeof(private_key)); ajo_age_clear(shared, sizeof(shared));
	return result;
}

static int ajo_age_hkdf_test(JSContext *ctx) {
	static const char expected_hex[] =
		"3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5b"
		"f34007208d5b887185865";
	uint8_t secret[22], salt[13], info[10], output[42], expected[42]; size_t index; int result = -1;
	memset(secret, 0x0b, sizeof(secret));
	for (index = 0; index < sizeof(salt); index++) { salt[index] = (uint8_t)index; }
	for (index = 0; index < sizeof(info); index++) { info[index] = (uint8_t)(0xf0 + index); }
	if (ajo_age_hex(expected_hex, expected, sizeof(expected)) == 0 &&
		ajo_age_hkdf(ctx, secret, sizeof(secret), salt, sizeof(salt), info,
			sizeof(info), output, sizeof(output)) == 0 &&
		!memcmp(output, expected, sizeof(output))) { result = 0; }
	ajo_age_clear(secret, sizeof(secret)); ajo_age_clear(output, sizeof(output)); return result;
}

static int ajo_age_chacha_test(JSContext *ctx) {
	static const char key_hex[] = "808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9f";
	static const char nonce_hex[] = "070000004041424344454647";
	static const char additional_hex[] = "50515253c0c1c2c3c4c5c6c7";
	static const char expected_hex[] =
		"d31a8d34648e60db7b86afbc53ef7ec2a4aded51296e08fea9e2b5a736ee62d6"
		"3dbea45e8ca9671282fafb69da92728b1a71de0a9e060b2905d6a5b67ecd3b36"
		"92ddbd7f2d778b8c9803aee328091b58fab324e4fad675945585808b4831d7bc"
		"3ff4def08e4b7a9de576d26586cec64b61161ae10b594f09e26a7e902ecbd0600691";
	static const uint8_t message[] =
		"Ladies and Gentlemen of the class of '99: If I could offer you only one tip for the future, sunscreen would be it.";
	uint8_t key[32], nonce[12], additional[12], output[130], expected[130]; size_t length = 0; int result = -1;
	if (ajo_age_hex(key_hex, key, sizeof(key)) == 0 && ajo_age_hex(nonce_hex, nonce, sizeof(nonce)) == 0 &&
		ajo_age_hex(additional_hex, additional, sizeof(additional)) == 0 &&
		ajo_age_hex(expected_hex, expected, sizeof(expected)) == 0 &&
		ajo_age_aead(ctx, key, nonce, additional, sizeof(additional), message,
			sizeof(message) - 1, output, sizeof(output), &length) == 0 &&
		length == sizeof(expected) && !memcmp(output, expected, sizeof(output))) { result = 0; }
	ajo_age_clear(key, sizeof(key)); ajo_age_clear(output, sizeof(output)); return result;
}

static int ajo_age_stream_nonce_test(void) {
	static const uint8_t expected[AJO_AGE_AEAD_NONCE_BYTES] = {
		0, 0, 0, 1, 2, 3, 4, 5, 6, 7, 8, 1
	};
	uint8_t nonce[AJO_AGE_AEAD_NONCE_BYTES];
	ajo_age_stream_nonce(nonce, UINT64_C(0x0102030405060708), 1);
	return memcmp(nonce, expected, sizeof(nonce)) ? -1 : 0;
}

static int ajo_age_selftest(JSContext *ctx) {
	psa_status_t status;
	if (ajo_age_tested > 0) { return 0; }
	if (ajo_age_tested < 0) { JS_ThrowInternalError(ctx, "age primitive self-test previously failed"); return -1; }
	status = psa_crypto_init();
	if (status != PSA_SUCCESS) { ajo_age_tested = -1; return ajo_age_error(ctx, "PSA crypto initialization", status); }
	if (ajo_age_x25519_test() < 0 || ajo_age_hkdf_test(ctx) < 0 ||
		ajo_age_chacha_test(ctx) < 0 || ajo_age_stream_nonce_test() < 0) {
		ajo_age_tested = -1;
		if (!JS_HasException(ctx)) { JS_ThrowInternalError(ctx, "age primitive self-test failed"); }
		return -1;
	}
	ajo_age_tested = 1; return 0;
}

static void ajo_age_stream_nonce(uint8_t nonce[AJO_AGE_AEAD_NONCE_BYTES],
	uint64_t counter, int final) {
	int index; memset(nonce, 0, AJO_AGE_AEAD_NONCE_BYTES);
	for (index = 10; index >= 3; index--) { nonce[index] = (uint8_t)counter; counter >>= 8; }
	nonce[11] = final ? 1 : 0;
}

static int ajo_age_read(JSContext *ctx, int fd, uint8_t *bytes, size_t length,
	off_t offset) {
	size_t done = 0;
	while (done < length) {
		ssize_t count = pread(fd, bytes + done, length - done, offset + (off_t)done);
		if (count < 0 && errno == EINTR) { continue; }
		if (count < 0) { JS_ThrowInternalError(ctx, "cannot read age input: %s", strerror(errno)); return -1; }
		if (!count) { JS_ThrowInternalError(ctx, "age input ended before its inspected length"); return -1; }
		done += (size_t)count;
	}
	return 0;
}

static int ajo_age_write(JSContext *ctx, int fd, const uint8_t *bytes,
	size_t length) {
	size_t done = 0;
	while (done < length) {
		ssize_t count = write(fd, bytes + done, length - done);
		if (count < 0 && errno == EINTR) { continue; }
		if (count < 0) { JS_ThrowInternalError(ctx, "cannot write age output: %s", strerror(errno)); return -1; }
		if (!count) { JS_ThrowInternalError(ctx, "age output write made no progress"); return -1; }
		done += (size_t)count;
	}
	return 0;
}

static int ajo_age_payload(JSContext *ctx, int input, int output,
	const uint8_t key[AJO_AGE_KEY_BYTES], uint64_t length) {
	uint8_t *plain = malloc(AJO_AGE_CHUNK_BYTES), *sealed = malloc(AJO_AGE_CHUNK_BYTES + AJO_AGE_TAG_BYTES);
	uint8_t nonce[AJO_AGE_AEAD_NONCE_BYTES]; uint64_t counter = 0, remaining = length, position = 0;
	size_t chunk, sealed_length; int final, result = -1;
	if (!plain || !sealed) { JS_ThrowOutOfMemory(ctx); goto done; }
	do {
		chunk = remaining > AJO_AGE_CHUNK_BYTES ? AJO_AGE_CHUNK_BYTES : (size_t)remaining;
		final = remaining <= AJO_AGE_CHUNK_BYTES;
		if ((chunk && ajo_age_read(ctx, input, plain, chunk, (off_t)position) < 0)) { goto done; }
		ajo_age_stream_nonce(nonce, counter, final);
		if (ajo_age_aead(ctx, key, nonce, NULL, 0, plain, chunk, sealed,
			AJO_AGE_CHUNK_BYTES + AJO_AGE_TAG_BYTES, &sealed_length) < 0) { goto done; }
		if (sealed_length != chunk + AJO_AGE_TAG_BYTES) {
			JS_ThrowInternalError(ctx, "age payload ciphertext length deviated from the v1 format"); goto done;
		}
		if (ajo_age_write(ctx, output, sealed, sealed_length) < 0) { goto done; }
		position += chunk; remaining -= chunk; counter++;
	} while (remaining);
	result = 0;
done:
	if (plain) { ajo_age_clear(plain, AJO_AGE_CHUNK_BYTES); }
	if (sealed) { ajo_age_clear(sealed, AJO_AGE_CHUNK_BYTES + AJO_AGE_TAG_BYTES); }
	free(plain); free(sealed); ajo_age_clear(nonce, sizeof(nonce)); return result;
}

static int ajo_age_encrypt(JSContext *ctx,
	const uint8_t recipient[AJO_AGE_RECIPIENT_BYTES], int input, int output,
	uint64_t length) {
	static const uint8_t wrap_info[] = "age-encryption.org/v1/X25519";
	static const uint8_t header_info[] = "header", payload_info[] = "payload";
	uint8_t file_key[AJO_AGE_FILE_KEY_BYTES], share[AJO_AGE_RECIPIENT_BYTES];
	uint8_t shared[AJO_AGE_KEY_BYTES], salt[AJO_AGE_RECIPIENT_BYTES * 2];
	uint8_t wrap_key[AJO_AGE_KEY_BYTES], wrapped[AJO_AGE_FILE_KEY_BYTES + AJO_AGE_TAG_BYTES];
	uint8_t header_key[AJO_AGE_KEY_BYTES], mac[AJO_AGE_KEY_BYTES];
	uint8_t payload_nonce[AJO_AGE_NONCE_BYTES], payload_key[AJO_AGE_KEY_BYTES];
	uint8_t zero_nonce[AJO_AGE_AEAD_NONCE_BYTES] = {0};
	char share_text[45], wrapped_text[45], mac_text[45], header[256];
	size_t wrapped_length = 0, header_length; psa_status_t status; int written, result = -1;
	status = psa_generate_random(file_key, sizeof(file_key));
	if (status != PSA_SUCCESS) { ajo_age_error(ctx, "age file-key generation", status); goto done; }
	if (ajo_age_ephemeral(ctx, recipient, share, shared) < 0) { goto done; }
	memcpy(salt, share, sizeof(share)); memcpy(salt + sizeof(share), recipient, AJO_AGE_RECIPIENT_BYTES);
	if (ajo_age_hkdf(ctx, shared, sizeof(shared), salt, sizeof(salt), wrap_info,
		sizeof(wrap_info) - 1, wrap_key, sizeof(wrap_key)) < 0 ||
		ajo_age_aead(ctx, wrap_key, zero_nonce, NULL, 0, file_key, sizeof(file_key),
			wrapped, sizeof(wrapped), &wrapped_length) < 0) { goto done; }
	if (wrapped_length != sizeof(wrapped) ||
		ajo_age_base64(share, sizeof(share), share_text, sizeof(share_text)) != 43 ||
		ajo_age_base64(wrapped, sizeof(wrapped), wrapped_text, sizeof(wrapped_text)) != 43) {
		JS_ThrowInternalError(ctx, "age X25519 stanza deviated from the v1 format"); goto done;
	}
	written = snprintf(header, sizeof(header), "age-encryption.org/v1\n-> X25519 %s\n%s\n---",
		share_text, wrapped_text);
	if (written < 0 || (size_t)written >= sizeof(header)) {
		JS_ThrowInternalError(ctx, "age header exceeded its fixed bound"); goto done;
	}
	header_length = (size_t)written;
	if (ajo_age_hkdf(ctx, file_key, sizeof(file_key), NULL, 0, header_info,
		sizeof(header_info) - 1, header_key, sizeof(header_key)) < 0 ||
		ajo_age_hmac(ctx, header_key, (const uint8_t *)header, header_length, mac) < 0 ||
		ajo_age_base64(mac, sizeof(mac), mac_text, sizeof(mac_text)) != 43) { goto done; }
	written = snprintf(header + header_length, sizeof(header) - header_length,
		" %s\n", mac_text);
	if (written != 45) { JS_ThrowInternalError(ctx, "age header MAC line deviated from the v1 format"); goto done; }
	if (ajo_age_write(ctx, output, (const uint8_t *)header,
		header_length + (size_t)written) < 0) { goto done; }
	status = psa_generate_random(payload_nonce, sizeof(payload_nonce));
	if (status != PSA_SUCCESS) { ajo_age_error(ctx, "age payload-nonce generation", status); goto done; }
	if (ajo_age_write(ctx, output, payload_nonce, sizeof(payload_nonce)) < 0 ||
		ajo_age_hkdf(ctx, file_key, sizeof(file_key), payload_nonce,
			sizeof(payload_nonce), payload_info, sizeof(payload_info) - 1,
			payload_key, sizeof(payload_key)) < 0 ||
		ajo_age_payload(ctx, input, output, payload_key, length) < 0) { goto done; }
	result = 0;
done:
	ajo_age_clear(file_key, sizeof(file_key)); ajo_age_clear(shared, sizeof(shared));
	ajo_age_clear(salt, sizeof(salt)); ajo_age_clear(wrap_key, sizeof(wrap_key));
	ajo_age_clear(wrapped, sizeof(wrapped)); ajo_age_clear(header_key, sizeof(header_key));
	ajo_age_clear(mac, sizeof(mac)); ajo_age_clear(payload_nonce, sizeof(payload_nonce));
	ajo_age_clear(payload_key, sizeof(payload_key)); ajo_age_clear(zero_nonce, sizeof(zero_nonce));
	return result;
}

static int ajo_age_text(JSContext *ctx, JSValueConst value, const char *name,
	char **output) {
	const char *text; size_t length;
	*output = NULL;
	if (!JS_IsString(value)) { JS_ThrowTypeError(ctx, "%s must be a string", name); return -1; }
	text = JS_ToCStringLen(ctx, &length, value); if (!text) { return -1; }
	if (!length || length > AJO_ARTIFACT_STRING_LIMIT || memchr(text, 0, length)) {
		JS_FreeCString(ctx, text); JS_ThrowTypeError(ctx, "%s must be 1 to 4096 bytes and contain no NUL", name); return -1;
	}
	*output = malloc(length + 1);
	if (!*output) { JS_FreeCString(ctx, text); JS_ThrowOutOfMemory(ctx); return -1; }
	memcpy(*output, text, length + 1); JS_FreeCString(ctx, text); return 0;
}

/* Borrows argv; owns copied paths, descriptors, and every native secret until return. */
JSValue ajo_age_encrypt_file(JSContext *ctx, JSValueConst this_value, int argc,
	JSValueConst *argv) {
	char *recipient_text = NULL, *input_path = NULL, *output_path = NULL; const char *base = NULL;
	uint8_t recipient[AJO_AGE_RECIPIENT_BYTES]; struct stat before, after;
	int input = -1, output = -1, directory = -1, output_created = 0, result = -1, saved;
	(void)this_value;
	memset(recipient, 0, sizeof(recipient));
	if (argc != 3) { return JS_ThrowTypeError(ctx, "ageEncryptFile requires recipient, inputPath, and outputPath"); }
	if (ajo_age_text(ctx, argv[0], "age recipient", &recipient_text) < 0 ||
		ajo_fs_path_value(ctx, argv[1], "age input path", &input_path) < 0 ||
		ajo_fs_path_value(ctx, argv[2], "age output path", &output_path) < 0) { goto done; }
	if (ajo_age_recipient(recipient_text, recipient) < 0) {
		JS_ThrowTypeError(ctx, "age recipient must be a canonical X25519 recipient"); goto done;
	}
	if (ajo_age_selftest(ctx) < 0) { goto done; }
	input = ajo_fs_open_authorized(ctx, input_path, O_RDONLY); if (input < 0) { goto done; }
	if (fstat(input, &before) < 0) {
		JS_ThrowInternalError(ctx, "cannot inspect age input: %s", strerror(errno)); goto done;
	}
	if (!S_ISREG(before.st_mode) || before.st_size < 0) {
		JS_ThrowTypeError(ctx, "age input path must name a regular file"); goto done;
	}
	directory = ajo_fs_open_parent_authorized(ctx, output_path, &base);
	if (directory < 0) { goto done; }
	output = openat(directory, base, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0600);
	if (output < 0) { JS_ThrowInternalError(ctx, "cannot create age output: %s", strerror(errno)); goto done; }
	output_created = 1;
	if (ajo_age_encrypt(ctx, recipient, input, output, (uint64_t)before.st_size) < 0) { goto done; }
	if (fstat(input, &after) < 0) {
		JS_ThrowInternalError(ctx, "cannot re-inspect age input: %s", strerror(errno)); goto done;
	}
	if (before.st_dev != after.st_dev || before.st_ino != after.st_ino ||
		before.st_size != after.st_size || before.st_mtim.tv_sec != after.st_mtim.tv_sec ||
		before.st_mtim.tv_nsec != after.st_mtim.tv_nsec || before.st_ctim.tv_sec != after.st_ctim.tv_sec ||
		before.st_ctim.tv_nsec != after.st_ctim.tv_nsec) {
		JS_ThrowInternalError(ctx, "age input changed during encryption"); goto done;
	}
	if (close(input) < 0) {
		input = -1;
		JS_ThrowInternalError(ctx, "cannot close age input: %s", strerror(errno)); goto done;
	}
	input = -1;
	if (fsync(output) < 0) { JS_ThrowInternalError(ctx, "cannot sync age output: %s", strerror(errno)); goto done; }
	if (close(output) < 0) {
		output = -1;
		JS_ThrowInternalError(ctx, "cannot close age output: %s", strerror(errno)); goto done;
	}
	output = -1;
	if (fsync(directory) < 0) {
		JS_ThrowInternalError(ctx, "cannot sync age output directory: %s", strerror(errno)); goto done;
	}
	result = 0;
done:
	if (input >= 0) { close(input); }
	if (output >= 0) { close(output); }
	if (result < 0 && output_created && directory >= 0) {
		saved = errno;
		if (unlinkat(directory, base, 0) == 0) { fsync(directory); }
		errno = saved;
	}
	if (directory >= 0) { close(directory); }
	ajo_age_clear(recipient, sizeof(recipient)); free(recipient_text); free(input_path); free(output_path);
	return result < 0 ? JS_EXCEPTION : JS_UNDEFINED;
}
