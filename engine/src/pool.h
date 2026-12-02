#ifndef AJO_POOL_H
#define AJO_POOL_H
#include "loop.h"
typedef struct AjoPool AjoPool;
typedef void AjoPoolRun(void *arg);
typedef void AjoPoolDone(JSContext *ctx, void *arg);
typedef void AjoPoolDiscard(JSContext *ctx, void *arg);
AjoPool *ajo_pool_new(AjoLoop *loop, JSContext *ctx);
/* The process pool, started on the first call; NULL with errno if it cannot start. */
AjoPool *ajo_pool_shared(AjoLoop *loop, JSContext *ctx);
void ajo_pool_shared_free(void);
/* Consumes arg on success; done or discard consumes its payload exactly once. */
int ajo_pool_submit(AjoPool *pool, AjoPoolRun *run, AjoPoolDone *done,
	AjoPoolDiscard *discard, void *arg);
void ajo_pool_free(AjoPool *pool);
#endif
