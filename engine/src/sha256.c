#include <errno.h>
#include <string.h>
#include <unistd.h>
#include "sha256.h"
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
void ajo_sha256_init(AjoSha256 *sha) {
	static const uint32_t initial[8] = { 0x6a09e667u, 0xbb67ae85u, 0x3c6ef372u, 0xa54ff53au,
		0x510e527fu, 0x9b05688cu, 0x1f83d9abu, 0x5be0cd19u };
	memcpy(sha->state, initial, sizeof(initial)); sha->length = 0; sha->used = 0;
}
void ajo_sha256_update(AjoSha256 *sha, const uint8_t *data, size_t length) {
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
void ajo_sha256_final(AjoSha256 *sha, uint8_t output[32]) {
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
void ajo_sha256_final_hex(AjoSha256 *sha, char output[65]) {
	static const char hex[] = "0123456789abcdef";
	uint8_t digest[32];
	int index;
	ajo_sha256_final(sha, digest);
	for (index = 0; index < 32; index++) {
		output[index * 2] = hex[digest[index] >> 4]; output[index * 2 + 1] = hex[digest[index] & 15];
	}
	output[64] = '\0';
}
void ajo_sha256_hex(const uint8_t *data, size_t length, char output[65]) {
	AjoSha256 sha;
	ajo_sha256_init(&sha); ajo_sha256_update(&sha, data, length); ajo_sha256_final_hex(&sha, output);
}
int ajo_sha256_fd(int fd, char output[65]) {
	uint8_t bytes[64 * 1024];
	AjoSha256 sha;
	ssize_t count;
	ajo_sha256_init(&sha);
	for (;;) {
		count = read(fd, bytes, sizeof(bytes));
		if (count < 0 && errno == EINTR) { continue; }
		if (count < 0) { return -1; }
		if (!count) { break; }
		ajo_sha256_update(&sha, bytes, (size_t)count);
	}
	ajo_sha256_final_hex(&sha, output); return 0;
}
