#ifndef AJO_HTTP1_H
#define AJO_HTTP1_H

#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/types.h>

/* HTTP/1.1 wire rules shared by the server (http.c), the client (net.c) and
   static files (static.c). Each side keeps its own start and header lines. */
typedef struct { uint8_t *data; size_t length, capacity; } AjoBuffer; /* Owns data. */
static inline int ajo_buffer_add(AjoBuffer *buffer, const void *data, size_t length) {
	size_t capacity; uint8_t *bytes;
	if (length > SIZE_MAX - buffer->length) return -1;
	if (buffer->length + length > buffer->capacity) {
		capacity = buffer->capacity ? buffer->capacity : 256;
		while (capacity < buffer->length + length) { if (capacity > SIZE_MAX / 2) { capacity = buffer->length + length; break; } capacity *= 2; }
		bytes = realloc(buffer->data, capacity); if (!bytes) return -1;
		buffer->data = bytes; buffer->capacity = capacity;
	}
	if (length) memcpy(buffer->data + buffer->length, data, length);
	buffer->length += length; return 0; }
static inline int ajo_buffer_text(AjoBuffer *buffer, const char *text) { return ajo_buffer_add(buffer, text, strlen(text)); }
static inline int ajo_http_token_char(unsigned char byte) { return byte > 32 && byte < 127 && !strchr("()<>@,;:\\\"/[]?={}\t", byte); }
static inline int ajo_http_token(const char *text) {
	const unsigned char *at = (const unsigned char *)text; if (!*at) return 0;
	while (*at) if (!ajo_http_token_char(*at++)) return 0;
	return 1; }
/* Field bytes: no CTL (NUL included) and no DEL; tab only where allowed. */
static inline int ajo_http_field(const char *text, size_t length, int allow_tab) {
	size_t index;
	for (index = 0; index < length; index++) {
		unsigned char byte = (unsigned char)text[index];
		if ((byte < 32 && (!allow_tab || byte != '\t')) || byte == 127) return 0;
	}
	return 1; }
static inline ssize_t ajo_http_crlf(const void *data, size_t length) {
	const uint8_t *bytes = data; size_t index;
	for (index = 0; index + 1 < length; index++) if (bytes[index] == '\r' && bytes[index + 1] == '\n') return (ssize_t)index;
	return -1; }
/* A nonempty run of ASCII digits in [start, end) that fits size_t. */
static inline int ajo_http_decimal(const char *start, const char *end, size_t *number) {
	size_t value = 0; if (start == end) return -1;
	for (; start < end; start++) { unsigned digit = (unsigned)(*start - '0'); if (digit > 9 || value > (SIZE_MAX - digit) / 10) return -1; value = value * 10 + digit; }
	*number = value; return 0; }
static inline int ajo_http_hex(int byte) {
	return byte >= '0' && byte <= '9' ? byte - '0' : byte >= 'a' && byte <= 'f' ? byte - 'a' + 10 :
		byte >= 'A' && byte <= 'F' ? byte - 'A' + 10 : -1; }
typedef enum { AJO_CHUNK_SIZE, AJO_CHUNK_DATA, AJO_CHUNK_CRLF, AJO_CHUNK_TRAILER } AjoChunkState;
typedef struct { AjoChunkState state; size_t left; } AjoChunk;
typedef enum { AJO_STEP_MORE, AJO_STEP_FRAME, AJO_STEP_DATA, AJO_STEP_DONE, AJO_STEP_MALFORMED } AjoChunkStep;
/* Advances one chunked-body step over input and sets *used to the bytes the
   caller consumes: framing (FRAME, DONE) or the first *used bytes of body
   (DATA). MORE and MALFORMED consume nothing; nothing is ever skipped. A size
   or trailer line longer than line_cap, an empty or overflowing hex size, a
   missing CRLF after data and a trailer that is not a valid field line are
   malformed. Extensions after ';' are ignored. */
static inline AjoChunkStep ajo_chunk_step(AjoChunk *chunk, const uint8_t *input, size_t length, size_t line_cap, size_t *used) {
	ssize_t end; size_t index, size = 0; const uint8_t *colon;
	*used = 0;
	if (chunk->state == AJO_CHUNK_DATA) {
		if (!length) return AJO_STEP_MORE;
		*used = length < chunk->left ? length : chunk->left; chunk->left -= *used;
		if (!chunk->left) chunk->state = AJO_CHUNK_CRLF;
		return AJO_STEP_DATA;
	}
	if (chunk->state == AJO_CHUNK_CRLF) {
		if (length < 2) return AJO_STEP_MORE;
		if (input[0] != '\r' || input[1] != '\n') return AJO_STEP_MALFORMED;
		chunk->state = AJO_CHUNK_SIZE; *used = 2; return AJO_STEP_FRAME;
	}
	end = ajo_http_crlf(input, length);
	if (end < 0) return length > line_cap ? AJO_STEP_MALFORMED : AJO_STEP_MORE;
	if ((size_t)end > line_cap) return AJO_STEP_MALFORMED;
	if (chunk->state == AJO_CHUNK_TRAILER) {
		if (!end) { *used = 2; return AJO_STEP_DONE; }
		colon = memchr(input, ':', (size_t)end);
		if (!colon || colon == input) return AJO_STEP_MALFORMED;
		for (index = 0; input + index < colon; index++) if (!ajo_http_token_char(input[index])) return AJO_STEP_MALFORMED;
		if (!ajo_http_field((const char *)colon + 1, (size_t)(input + end - colon - 1), 1)) return AJO_STEP_MALFORMED;
		*used = (size_t)end + 2; return AJO_STEP_FRAME;
	}
	for (index = 0; index < (size_t)end && input[index] != ';'; index++) {
		int digit = ajo_http_hex(input[index]);
		if (digit < 0 || size > (SIZE_MAX - (size_t)digit) / 16) return AJO_STEP_MALFORMED;
		size = size * 16 + (size_t)digit;
	}
	if (!index) return AJO_STEP_MALFORMED;
	chunk->left = size; chunk->state = size ? AJO_CHUNK_DATA : AJO_CHUNK_TRAILER;
	*used = (size_t)end + 2; return AJO_STEP_FRAME; }

#endif
