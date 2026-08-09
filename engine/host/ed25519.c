#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "../vendor/tweetnacl/tweetnacl.h"
#include "ed25519.h"

void randombytes(unsigned char *p, unsigned long long n) {
	(void)p;
	(void)n;
	abort();
}

int ajo_ed25519_verify(const uint8_t *pubkey32, const uint8_t *data,
	size_t data_len, const uint8_t *sig64) {
	unsigned char *message = NULL, *signed_message = NULL;
	unsigned long long message_len;
	size_t signed_len;
	int result = -1;

	if (data_len > SIZE_MAX - 64) { return -1; }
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
