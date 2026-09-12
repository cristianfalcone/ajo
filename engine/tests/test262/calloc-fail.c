#include <errno.h>
#include <stddef.h>

/* Link only into the allocation-failure runner; never into shipped tools. */
void *__wrap_calloc(size_t count, size_t size)
{
	(void)count;
	(void)size;
	errno = ENOMEM;
	return NULL;
}
