#ifndef AJO_SHA256_H
#define AJO_SHA256_H
#include <stddef.h>
#include <stdint.h>
typedef struct {
	uint32_t state[8];
	uint64_t length;
	uint8_t block[64];
	size_t used;
} AjoSha256;
void ajo_sha256_init(AjoSha256 *sha);
void ajo_sha256_update(AjoSha256 *sha, const uint8_t *data, size_t length);
void ajo_sha256_final(AjoSha256 *sha, uint8_t output[32]);
/* Finishes sha as 64 lowercase hex digits and a NUL. */
void ajo_sha256_final_hex(AjoSha256 *sha, char output[65]);
void ajo_sha256_hex(const uint8_t *data, size_t length, char output[65]);
/* Hashes a borrowed descriptor from its position to end of file; -1 with errno. */
int ajo_sha256_fd(int fd, char output[65]);
#endif
