#ifndef AJO_WIPE_H
#define AJO_WIPE_H

#include <stddef.h>
#include <stdint.h>

/* Overwrites borrowed storage with volatile writes; retains and frees nothing. */
static inline void ajo_wipe(void *data, size_t length) {
	volatile uint8_t *bytes = data;
	while (length) { bytes[--length] = 0; }
}

#endif
