#include <errno.h>
#include <pthread.h>
#include <stdint.h>
#include <stdlib.h>
#include <sys/epoll.h>
#include <sys/eventfd.h>
#include <unistd.h>
#include "pool.h"
#define AJO_POOL_MAX_THREADS 4
typedef struct AjoPoolJob AjoPoolJob;
struct AjoPoolJob {
	AjoPoolRun *run;
	AjoPoolDone *done;
	AjoPoolDiscard *discard;
	void *arg;
	AjoPoolJob *next;
}; /* Owns the node and arg until done or discard consumes the payload. */
struct AjoPool {
	AjoLoop *loop;
	JSContext *ctx;
	int completion_fd, shutdown;
	pthread_mutex_t mutex;
	pthread_cond_t condition;
	pthread_t threads[AJO_POOL_MAX_THREADS];
	size_t thread_count, outstanding;
	AjoPoolJob *pending_head, *pending_tail;
	AjoPoolJob *completed_head, *completed_tail;
};
static AjoPool *ajo_shared_pool;
static AjoPoolJob *ajo_pool_pop(AjoPoolJob **head, AjoPoolJob **tail) {
	AjoPoolJob *job = *head;
	if (job) {
		*head = job->next;
		if (!*head) {
			*tail = NULL;
		}
		job->next = NULL;
	}
	return job;
}
static void ajo_pool_push(AjoPoolJob **head, AjoPoolJob **tail, AjoPoolJob *job) {
	if (*tail) {
		(*tail)->next = job;
	} else {
		*head = job;
	}
	*tail = job;
}
static void *ajo_pool_worker(void *opaque) {
	AjoPool *pool = opaque;
	for (;;) {
		AjoPoolJob *job;
		uint64_t signal = 1;
		ssize_t count;
		pthread_mutex_lock(&pool->mutex);
		while (!pool->pending_head && !pool->shutdown) {
			pthread_cond_wait(&pool->condition, &pool->mutex);
		}
		if (pool->shutdown) {
			pthread_mutex_unlock(&pool->mutex);
			return NULL;
		}
		job = ajo_pool_pop(&pool->pending_head, &pool->pending_tail);
		pthread_mutex_unlock(&pool->mutex);
		job->run(job->arg);
		pthread_mutex_lock(&pool->mutex);
		ajo_pool_push(&pool->completed_head, &pool->completed_tail, job);
		do {
			count = write(pool->completion_fd, &signal, sizeof(signal));
		} while (count < 0 && errno == EINTR);
		pthread_mutex_unlock(&pool->mutex);
	}
}
static void ajo_pool_drain(AjoLoop *loop, int fd, int events, void *opaque) {
	AjoPool *pool = opaque; uint64_t value; ssize_t count;
	(void)events;
	for (;;) {
		do {
			count = read(fd, &value, sizeof(value));
		} while (count < 0 && errno == EINTR);
		if (count < 0) {
			break;
		}
	}
	for (;;) {
		AjoPoolJob *job;
		pthread_mutex_lock(&pool->mutex);
		job = ajo_pool_pop(&pool->completed_head, &pool->completed_tail);
		pthread_mutex_unlock(&pool->mutex);
		if (!job) {
			break;
		}
		job->done(pool->ctx, job->arg);
		free(job);
		pool->outstanding--;
	}
	if (!pool->outstanding) {
		ajo_loop_del_fd(loop, fd);
	}
}
AjoPool *ajo_pool_new(AjoLoop *loop, JSContext *ctx) {
	AjoPool *pool = calloc(1, sizeof(*pool)); size_t target; long processors; int code;
	if (!pool) { return NULL; }
	pool->loop = loop; pool->ctx = ctx; pool->completion_fd = -1;
	processors = sysconf(_SC_NPROCESSORS_ONLN);
	target = processors > 0 ? (size_t)processors : 1;
	if (target > AJO_POOL_MAX_THREADS) {
		target = AJO_POOL_MAX_THREADS;
	}
	code = pthread_mutex_init(&pool->mutex, NULL);
	if (code) {
		errno = code;
		free(pool);
		return NULL;
	}
	code = pthread_cond_init(&pool->condition, NULL);
	if (code) {
		errno = code;
		pthread_mutex_destroy(&pool->mutex);
		free(pool);
		return NULL;
	}
	pool->completion_fd = eventfd(0, EFD_NONBLOCK | EFD_CLOEXEC);
	if (pool->completion_fd < 0) {
		code = errno; ajo_pool_free(pool); errno = code;
		return NULL;
	}
	for (pool->thread_count = 0; pool->thread_count < target; pool->thread_count++) {
		code = pthread_create(&pool->threads[pool->thread_count], NULL, ajo_pool_worker, pool);
		if (code) {
			ajo_pool_free(pool); errno = code;
			return NULL;
		}
	}
	return pool;
}
AjoPool *ajo_pool_shared(AjoLoop *loop, JSContext *ctx) {
	if (!ajo_shared_pool) {
		ajo_shared_pool = ajo_pool_new(loop, ctx);
	}
	return ajo_shared_pool;
}
void ajo_pool_shared_free(void) {
	ajo_pool_free(ajo_shared_pool);
	ajo_shared_pool = NULL;
}
int ajo_pool_submit(AjoPool *pool, AjoPoolRun *run, AjoPoolDone *done,
	AjoPoolDiscard *discard, void *arg) {
	AjoPoolJob *job;
	if (!pool || !run || !done || !discard || !arg) {
		errno = EINVAL;
		return -1;
	}
	job = malloc(sizeof(*job));
	if (!job) {
		return -1;
	}
	*job = (AjoPoolJob){ .run = run, .done = done, .discard = discard, .arg = arg };
	if (!pool->outstanding && ajo_loop_add_fd(pool->loop, pool->completion_fd,
		EPOLLIN, ajo_pool_drain, pool) < 0) {
		free(job);
		return -1;
	}
	pool->outstanding++;
	pthread_mutex_lock(&pool->mutex);
	ajo_pool_push(&pool->pending_head, &pool->pending_tail, job);
	pthread_cond_signal(&pool->condition);
	pthread_mutex_unlock(&pool->mutex);
	return 0;
}
static void ajo_pool_discard(AjoPool *pool, AjoPoolJob *job) {
	job->discard(pool->ctx, job->arg);
	free(job);
}
void ajo_pool_free(AjoPool *pool) {
	AjoPoolJob *job; size_t index;
	if (!pool) {
		return;
	}
	pthread_mutex_lock(&pool->mutex);
	pool->shutdown = 1;
	pthread_cond_broadcast(&pool->condition);
	pthread_mutex_unlock(&pool->mutex);
	for (index = 0; index < pool->thread_count; index++) {
		pthread_join(pool->threads[index], NULL);
	}
	/* Discard callbacks run on the owning thread while loop and context live. */
	if (pool->outstanding) {
		ajo_loop_del_fd(pool->loop, pool->completion_fd);
	}
	while ((job = ajo_pool_pop(&pool->pending_head, &pool->pending_tail))) {
		ajo_pool_discard(pool, job);
	}
	while ((job = ajo_pool_pop(&pool->completed_head, &pool->completed_tail))) {
		ajo_pool_discard(pool, job);
	}
	if (pool->completion_fd >= 0) {
		close(pool->completion_fd);
	}
	pthread_cond_destroy(&pool->condition);
	pthread_mutex_destroy(&pool->mutex);
	free(pool);
}
