#ifndef AJO_FILEBODY_H
#define AJO_FILEBODY_H

#include <stddef.h>
#include <sys/types.h>
#include "quickjs.h"

typedef struct {
	int fd;
	off_t offset;
	size_t remaining;
} AjoFileBody;

int ajo_file_body_register(JSRuntime *runtime);
JSValue ajo_file_body_new(JSContext *ctx, int fd, off_t offset, size_t length); /* Borrows fd; returns owned value that owns fd on success. */
AjoFileBody *ajo_file_body_get(JSValueConst value); /* Borrows value and returned pointer. */
void ajo_file_body_discard(AjoFileBody *body); /* Borrows body; closes its fd at most once. */

#endif
