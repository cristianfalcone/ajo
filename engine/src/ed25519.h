#ifndef AJO_ED25519_H
#define AJO_ED25519_H

#include <stddef.h>
#include <stdint.h>

int ajo_ed25519_verify(const uint8_t *pubkey32, const uint8_t *data,
	size_t data_len, const uint8_t *sig64);
int ajo_ed25519_public_key_valid(const uint8_t pubkey32[32]);
/* Draws its seed from the PSA RNG, which the caller has initialized. */
int ajo_ed25519_keypair(uint8_t pubkey32[32], uint8_t seed32[32]);
int ajo_ed25519_sign(const uint8_t seed32[32], const uint8_t pubkey32[32],
	const uint8_t *data, size_t data_len, uint8_t sig64[64]);

#endif
