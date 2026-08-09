#ifndef AJO_POOL_H
#define AJO_POOL_H
#include "loop.h"
typedef struct AjoPool AjoPool;
AjoPool *ajo_pool_new(AjoLoop *loop, JSContext *ctx);
AjoPool *ajo_pool_shared(AjoLoop *loop, JSContext *ctx);
void ajo_pool_shared_free(void);
int ajo_pool_submit(AjoPool *pool, void *(*run)(void *arg),
	void (*done)(JSContext *ctx, void *arg, void *result), void *arg);
void ajo_pool_free(AjoPool *pool);
#endif
