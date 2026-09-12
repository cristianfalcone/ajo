#define _GNU_SOURCE 1
#include <errno.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>
#include "loop.h"
#include "pool.h"

typedef struct {
	atomic_int ran;
	atomic_int done;
	atomic_int discarded;
	atomic_int discarded_running;
	atomic_int discarded_queued;
} Counts;

typedef struct {
	Counts *counts;
	int delay_ms;
	int started;
} Job;

static void run(void *opaque)
{
	Job *job = opaque;
	struct timespec delay = {0, job->delay_ms * 1000000L};
	job->started = 1;
	atomic_fetch_add(&job->counts->ran, 1);
	while (nanosleep(&delay, &delay) < 0 && errno == EINTR) {}
}

static void done(JSContext *ctx, void *opaque)
{
	Job *job = opaque;
	(void)ctx;
	atomic_fetch_add(&job->counts->done, 1);
	free(job);
}

static void discard(JSContext *ctx, void *opaque)
{
	Job *job = opaque;
	(void)ctx;
	atomic_fetch_add(&job->counts->discarded, 1);
	atomic_fetch_add(job->started ? &job->counts->discarded_running :
		&job->counts->discarded_queued, 1);
	free(job);
}

static Job *job_new(Counts *counts, int delay_ms)
{
	Job *job = malloc(sizeof(*job));
	if (job) *job = (Job){counts, delay_ms, 0};
	return job;
}

static int fail(const char *message)
{
	fprintf(stderr, "[ajo] [error] pool test: %s\n", message);
	return 1;
}

int main(void)
{
	JSRuntime *runtime = NULL;
	JSContext *ctx = NULL;
	AjoLoop *loop = NULL;
	AjoPool *pool = NULL;
	Counts normal = {0}, teardown = {0};
	const char *error = "cannot initialize pool test";
	int index, status = 1;
	Job *job;

	runtime = JS_NewRuntime();
	ctx = runtime ? JS_NewContextRaw(runtime) : NULL;
	loop = runtime ? ajo_loop_new(runtime) : NULL;
	pool = loop && ctx ? ajo_pool_new(loop, ctx) : NULL;
	if (!pool) goto cleanup;

	job = job_new(&normal, 0);
	if (!job) goto cleanup;
	errno = 0;
	if (ajo_pool_submit(pool, run, done, NULL, job) != -1 || errno != EINVAL ||
		atomic_load(&normal.ran) || atomic_load(&normal.done) ||
		atomic_load(&normal.discarded)) {
		error = "failed submit consumed its caller-owned payload";
		free(job);
		goto cleanup;
	}
	free(job);

	job = job_new(&normal, 0);
	if (!job) goto cleanup;
	if (ajo_pool_submit(pool, run, done, discard, job) < 0) {
		free(job);
		goto cleanup;
	}
	if (ajo_loop_run(loop, ctx) || atomic_load(&normal.ran) != 1 ||
		atomic_load(&normal.done) != 1 || atomic_load(&normal.discarded)) {
		error = "completed job was not consumed exactly once";
		goto cleanup;
	}
	ajo_pool_free(pool); pool = NULL;
	ajo_loop_free(loop); loop = NULL;
	JS_FreeContext(ctx); ctx = NULL;
	JS_FreeRuntime(runtime); runtime = NULL;

	runtime = JS_NewRuntime();
	ctx = runtime ? JS_NewContextRaw(runtime) : NULL;
	loop = runtime ? ajo_loop_new(runtime) : NULL;
	pool = loop && ctx ? ajo_pool_new(loop, ctx) : NULL;
	if (!pool) goto cleanup;
	for (index = 0; index < 32; index++) {
		job = job_new(&teardown, 100);
		if (!job) goto cleanup;
		if (ajo_pool_submit(pool, run, done, discard, job) < 0) {
			free(job);
			goto cleanup;
		}
	}
	for (index = 0; index < 1000 && !atomic_load(&teardown.ran); index++) {
		struct timespec poll = {0, 1000000L};
		while (nanosleep(&poll, &poll) < 0 && errno == EINTR) {}
	}
	if (!atomic_load(&teardown.ran) || atomic_load(&teardown.ran) >= 32) {
		error = "teardown fixture did not contain running and queued jobs";
		goto cleanup;
	}
	ajo_pool_free(pool); pool = NULL;
	if (atomic_load(&teardown.done) || atomic_load(&teardown.discarded) != 32 ||
		!atomic_load(&teardown.discarded_running) ||
		!atomic_load(&teardown.discarded_queued) ||
		atomic_load(&teardown.discarded_running) +
			atomic_load(&teardown.discarded_queued) != 32) {
		error = "teardown did not discard queued and completed payloads exactly once";
		goto cleanup;
	}
	status = 0;
cleanup:
	ajo_pool_free(pool);
	ajo_loop_free(loop);
	if (ctx) JS_FreeContext(ctx);
	if (runtime) JS_FreeRuntime(runtime);
	if (status) return fail(error);
	puts("[ajo] pool tests passed");
	return 0;
}
