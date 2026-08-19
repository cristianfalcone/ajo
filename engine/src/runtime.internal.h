#ifndef AJO_RUNTIME_INTERNAL_H
#define AJO_RUNTIME_INTERNAL_H

#include <stddef.h>
#include <stdint.h>

/* Mutates a borrowed WTF-8 buffer in place and retains nothing. */
void ajo_wtf8_fix_surrogates(uint8_t *bytes, size_t length);

#endif
