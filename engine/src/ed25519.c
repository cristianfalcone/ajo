#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <psa/crypto.h>

#include "../vendor/tweetnacl/tweetnacl.h"
#include "ed25519.h"

static const uint8_t *ajo_ed25519_seed;
static psa_status_t ajo_ed25519_random_status;

static const uint8_t ajo_ed25519_low_order[8][32] = {
	{0x01},
	{0xc7, 0x17, 0x6a, 0x70, 0x3d, 0x4d, 0xd8, 0x4f,
		0xba, 0x3c, 0x0b, 0x76, 0x0d, 0x10, 0x67, 0x0f,
		0x2a, 0x20, 0x53, 0xfa, 0x2c, 0x39, 0xcc, 0xc6,
		0x4e, 0xc7, 0xfd, 0x77, 0x92, 0xac, 0x03, 0x7a},
	{0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
		0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
		0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
		0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x80},
	{0x26, 0xe8, 0x95, 0x8f, 0xc2, 0xb2, 0x27, 0xb0,
		0x45, 0xc3, 0xf4, 0x89, 0xf2, 0xef, 0x98, 0xf0,
		0xd5, 0xdf, 0xac, 0x05, 0xd3, 0xc6, 0x33, 0x39,
		0xb1, 0x38, 0x02, 0x88, 0x6d, 0x53, 0xfc, 0x05},
	{0xec, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
		0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
		0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
		0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x7f},
	{0x26, 0xe8, 0x95, 0x8f, 0xc2, 0xb2, 0x27, 0xb0,
		0x45, 0xc3, 0xf4, 0x89, 0xf2, 0xef, 0x98, 0xf0,
		0xd5, 0xdf, 0xac, 0x05, 0xd3, 0xc6, 0x33, 0x39,
		0xb1, 0x38, 0x02, 0x88, 0x6d, 0x53, 0xfc, 0x85},
	{0x00},
	{0xc7, 0x17, 0x6a, 0x70, 0x3d, 0x4d, 0xd8, 0x4f,
		0xba, 0x3c, 0x0b, 0x76, 0x0d, 0x10, 0x67, 0x0f,
		0x2a, 0x20, 0x53, 0xfa, 0x2c, 0x39, 0xcc, 0xc6,
		0x4e, 0xc7, 0xfd, 0x77, 0x92, 0xac, 0x03, 0xfa},
};
static const uint8_t ajo_ed25519_prime[32] = {
	0xed, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
	0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
	0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
	0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x7f,
};
static const uint8_t ajo_ed25519_order[32] = {
	0xed, 0xd3, 0xf5, 0x5c, 0x1a, 0x63, 0x12, 0x58,
	0xd6, 0x9c, 0xf7, 0xa2, 0xde, 0xf9, 0xde, 0x14,
	0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
	0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x10,
};

static void ajo_ed25519_clear(void *pointer, size_t length) {
	volatile uint8_t *bytes = pointer;
	while (length) { bytes[--length] = 0; }
}

static int ajo_ed25519_less(const uint8_t value[32], const uint8_t limit[32],
	int point) {
	uint16_t borrow = 0, difference; size_t index;
	for (index = 0; index < 32; index++) {
		uint16_t byte = value[index];
		if (point && index == 31) { byte &= 0x7f; }
		difference = (uint16_t)(byte - limit[index] - borrow);
		borrow = difference >> 15;
	}
	return (int)borrow;
}

static int ajo_ed25519_small_order(const uint8_t point[32]) {
	uint32_t found = 0; size_t candidate, index;
	for (candidate = 0; candidate < sizeof(ajo_ed25519_low_order) /
		sizeof(*ajo_ed25519_low_order); candidate++) {
		uint32_t different = 0;
		for (index = 0; index < 32; index++) {
			uint8_t mask = index == 31 ? 0x7f : 0xff;
			different |= (point[index] & mask) ^
				(ajo_ed25519_low_order[candidate][index] & mask);
		}
		found |= (different - 1) >> 31;
	}
	return (int)(found & 1);
}

int ajo_ed25519_public_key_valid(const uint8_t pubkey32[32]) {
	return ajo_ed25519_less(pubkey32, ajo_ed25519_prime, 1) &&
		!ajo_ed25519_small_order(pubkey32);
}

void randombytes(unsigned char *p, unsigned long long n) {
	if (ajo_ed25519_seed && n == 32) {
		memcpy(p, ajo_ed25519_seed, 32); return;
	}
	ajo_ed25519_random_status = psa_generate_random(p, (size_t)n);
	if (ajo_ed25519_random_status != PSA_SUCCESS) { ajo_ed25519_clear(p, (size_t)n); }
}

static int ajo_ed25519_expand(const uint8_t seed32[32], uint8_t pubkey32[32],
	uint8_t secret64[64]) {
	int result;
	ajo_ed25519_seed = seed32; result = crypto_sign_keypair(pubkey32, secret64);
	ajo_ed25519_seed = NULL; return result;
}

int ajo_ed25519_keypair(uint8_t pubkey32[32], uint8_t seed32[32]) {
	uint8_t secret[64]; psa_status_t status; int result = -1;
	status = psa_crypto_init();
	if (status != PSA_SUCCESS) {
		ajo_ed25519_clear(pubkey32, 32); ajo_ed25519_clear(seed32, 32); return -1;
	}
	ajo_ed25519_random_status = PSA_SUCCESS;
	if (crypto_sign_keypair(pubkey32, secret) == 0 &&
		ajo_ed25519_random_status == PSA_SUCCESS) {
		memcpy(seed32, secret, 32); result = 0;
	}
	if (result < 0) { ajo_ed25519_clear(pubkey32, 32); ajo_ed25519_clear(seed32, 32); }
	ajo_ed25519_clear(secret, sizeof(secret)); return result;
}

int ajo_ed25519_sign(const uint8_t seed32[32], const uint8_t pubkey32[32],
	const uint8_t *data, size_t data_len, uint8_t sig64[64]) {
	static const uint8_t empty;
	uint8_t derived[32], secret[64]; unsigned char *signed_message = NULL;
	unsigned long long signed_len = 0; int result = -1;
	if (data_len > SIZE_MAX - 64 || ajo_ed25519_expand(seed32, derived, secret) != 0) { goto done; }
	if (memcmp(derived, pubkey32, sizeof(derived))) { result = -2; goto done; }
	signed_message = malloc(data_len + 64); if (!signed_message) { goto done; }
	if (!data) { data = &empty; }
	if (crypto_sign(signed_message, &signed_len, data, data_len, secret) == 0 &&
		signed_len == data_len + 64) {
		memcpy(sig64, signed_message, 64); result = 0;
	}
done:
	ajo_ed25519_clear(derived, sizeof(derived)); ajo_ed25519_clear(secret, sizeof(secret));
	if (signed_message) { ajo_ed25519_clear(signed_message, data_len + 64); }
	free(signed_message); if (result < 0) { ajo_ed25519_clear(sig64, 64); } return result;
}

int ajo_ed25519_verify(const uint8_t *pubkey32, const uint8_t *data,
	size_t data_len, const uint8_t *sig64) {
	static const uint8_t empty;
	unsigned char *message = NULL, *signed_message = NULL;
	unsigned long long message_len;
	size_t signed_len;
	int result = -1;

	if (!ajo_ed25519_public_key_valid(pubkey32) ||
		!ajo_ed25519_less(sig64, ajo_ed25519_prime, 1) ||
		ajo_ed25519_small_order(sig64) ||
		!ajo_ed25519_less(sig64 + 32, ajo_ed25519_order, 0)) { return 0; }
	if (data_len > SIZE_MAX - 64) { return -1; }
	if (!data) { data = &empty; }
	signed_len = 64 + data_len;
	signed_message = malloc(signed_len);
	message = malloc(signed_len);
	if (!signed_message || !message) { goto done; }
	memcpy(signed_message, sig64, 64);
	memcpy(signed_message + 64, data, data_len);
	result = crypto_sign_open(message, &message_len, signed_message, signed_len,
		pubkey32) == 0 && message_len == data_len &&
		!memcmp(message, data, data_len);

done:
	free(message);
	free(signed_message);
	return result;
}
