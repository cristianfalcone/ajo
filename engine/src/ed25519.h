#ifndef AJO_ED25519_H
#define AJO_ED25519_H

#include <stddef.h>
#include <stdint.h>

int ajo_ed25519_verify(const uint8_t *pubkey32, const uint8_t *data,
	size_t data_len, const uint8_t *sig64);

#endif
