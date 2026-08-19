#define _GNU_SOURCE 1
#include <errno.h>
#include <limits.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/epoll.h>
#include <sys/eventfd.h>
#include <sys/signalfd.h>
#include <time.h>
#include <unistd.h>
#include "loop.h"
#define AJO_SHUTDOWN_CAP 4
#define AJO_REJECTION_CAP 64
typedef struct {
	int64_t id;
	int64_t deadline, interval;
	JSValue func;
	int argc; JSValue *argv;
} AjoTimer; /* Owns func, argv, and every argv value. */
typedef struct {
	int fd; AjoFdCallback *callback; void *opaque;
} AjoWatch;
typedef struct { AjoShutdownCallback *callback; void *opaque; } AjoShutdown;
typedef struct {
	void *key; JSContext *ctx; JSValue promise, reason;
} AjoRejection; /* Owns promise and reason; key is the promise object's stable pointer. */
struct AjoLoop {
	JSRuntime *runtime;
	int epoll_fd, wake_fd, signal_fd, fatal_error, draining, forced, shutdown_ms, mask_set;
	int64_t next_id, epoch;
	int64_t shutdown_deadline;
	int64_t active_id; int active_cancelled;
	AjoTimer *timers; size_t timer_count, timer_capacity;
	AjoWatch *watches; size_t watch_count, watch_capacity;
	struct epoll_event *ready; int ready_count, ready_index;
	AjoRejection *rejections; size_t rejection_count, rejection_capacity;
	int rejection_overflow;
	AjoShutdown shutdown[AJO_SHUTDOWN_CAP]; size_t shutdown_count; sigset_t old_mask;
};
static int64_t ajo_now(void) {
	struct timespec time; if (clock_gettime(CLOCK_MONOTONIC, &time) < 0) return -1;
	return (int64_t)time.tv_sec * 1000 + time.tv_nsec / 1000000;
}
static int ajo_timer_before(const AjoTimer *left, const AjoTimer *right) {
	return left->deadline < right->deadline || (left->deadline == right->deadline && left->id < right->id);
}
static void ajo_timer_swap(AjoTimer *left, AjoTimer *right) {
	AjoTimer timer = *left; *left = *right; *right = timer;
}
static void ajo_heap_up(AjoLoop *loop, size_t index) {
	while (index) {
		size_t parent = (index - 1) / 2;
		if (!ajo_timer_before(&loop->timers[index], &loop->timers[parent])) break;
		ajo_timer_swap(&loop->timers[index], &loop->timers[parent]); index = parent;
	}
}
static void ajo_heap_down(AjoLoop *loop, size_t index) {
	for (;;) {
		size_t left = index * 2 + 1, best = index;
		if (left < loop->timer_count && ajo_timer_before(&loop->timers[left], &loop->timers[best])) best = left;
		if (left + 1 < loop->timer_count && ajo_timer_before(&loop->timers[left + 1], &loop->timers[best])) best = left + 1;
		if (best == index) break;
		ajo_timer_swap(&loop->timers[index], &loop->timers[best]); index = best;
	}
}
static int ajo_timer_push(AjoLoop *loop, AjoTimer timer) { /* Consumes timer on success. */
	if (loop->timer_count == loop->timer_capacity) {
		size_t capacity = loop->timer_capacity ? loop->timer_capacity * 2 : 8;
		AjoTimer *timers;
		if (capacity < loop->timer_capacity || capacity > SIZE_MAX / sizeof(*timers)) return -1;
		timers = realloc(loop->timers, capacity * sizeof(*timers));
		if (!timers) return -1;
		loop->timers = timers; loop->timer_capacity = capacity;
	}
	loop->timers[loop->timer_count] = timer;
	ajo_heap_up(loop, loop->timer_count++); return 0;
}
static AjoTimer ajo_timer_take(AjoLoop *loop, size_t index) { /* Returns an owned timer. */
	AjoTimer timer = loop->timers[index];
	loop->timer_count--;
	if (index != loop->timer_count) {
		loop->timers[index] = loop->timers[loop->timer_count];
		if (index && ajo_timer_before(&loop->timers[index],
			&loop->timers[(index - 1) / 2])) ajo_heap_up(loop, index);
		else ajo_heap_down(loop, index);
	}
	return timer;
}
static void ajo_timer_free(AjoLoop *loop, AjoTimer *timer) { /* Consumes owned values. */
	int index;
	for (index = 0; index < timer->argc; index++) JS_FreeValueRT(loop->runtime, timer->argv[index]);
	free(timer->argv); JS_FreeValueRT(loop->runtime, timer->func);
}
static void ajo_dump_value(JSContext *ctx, JSValueConst exception) {
	JSValue stack = JS_UNDEFINED;
	const char *text = JS_ToCString(ctx, exception), *trace = NULL;
	fprintf(stderr, "[ajo] [error] %s\n", text ? text : "JavaScript exception");
	if (JS_IsObject(exception)) {
		stack = JS_GetPropertyStr(ctx, exception, "stack");
		if (!JS_IsException(stack) && !JS_IsUndefined(stack)) trace = JS_ToCString(ctx, stack);
		if (trace) fprintf(stderr, "%s\n", trace);
	}
	JS_FreeCString(ctx, trace); JS_FreeCString(ctx, text);
	JS_FreeValue(ctx, stack);
}
static void ajo_dump_exception(JSContext *ctx) {
	JSValue exception = JS_GetException(ctx);
	ajo_dump_value(ctx, exception); JS_FreeValue(ctx, exception);
}
void ajo_loop_dump_exception(JSContext *ctx) { ajo_dump_exception(ctx); }
static void ajo_rejection_tracker(JSContext *ctx, JSValueConst promise,
	JSValueConst reason, bool is_handled, void *opaque) {
	AjoLoop *loop = opaque; void *pointer = JS_VALUE_GET_PTR(promise);
	size_t index, capacity; AjoRejection *rejections;
	for (index = 0; index < loop->rejection_count; index++) {
		if (loop->rejections[index].key == pointer) { break; }
	}
	if (is_handled) {
		if (index < loop->rejection_count) {
			JS_FreeValue(ctx, loop->rejections[index].promise);
			JS_FreeValue(ctx, loop->rejections[index].reason);
			loop->rejections[index] = loop->rejections[--loop->rejection_count];
		}
		return;
	}
	if (index < loop->rejection_count) { return; }
	if (loop->rejection_count == AJO_REJECTION_CAP) {
		loop->rejection_overflow = 1; return;
	}
	if (loop->rejection_count == loop->rejection_capacity) {
		capacity = loop->rejection_capacity ? loop->rejection_capacity * 2 : 8;
		rejections = realloc(loop->rejections, capacity * sizeof(*rejections));
		if (!rejections) { loop->rejection_overflow = 1; return; }
		loop->rejections = rejections; loop->rejection_capacity = capacity;
	}
	loop->rejections[loop->rejection_count++] =
		(AjoRejection){pointer, ctx, JS_DupValue(ctx, promise), JS_DupValue(ctx, reason)};
}
static void ajo_rejections_fatal(AjoLoop *loop) {
	size_t index;
	if (!loop->rejection_count && !loop->rejection_overflow) { return; }
	fputs("[ajo] [error] unhandled promise rejection\n", stderr);
	if (loop->rejection_count) {
		ajo_dump_value(loop->rejections[0].ctx, loop->rejections[0].reason);
	}
	for (index = 0; index < loop->rejection_count; index++) {
		JS_FreeValueRT(loop->runtime, loop->rejections[index].promise);
		JS_FreeValueRT(loop->runtime, loop->rejections[index].reason);
	}
	free(loop->rejections); fflush(stderr); _Exit(1);
}
static void ajo_drain_jobs(AjoLoop *loop) {
	JSContext *ctx; int jobs;
	while ((jobs = JS_ExecutePendingJob(loop->runtime, &ctx)) != 0)
		if (jobs < 0) ajo_dump_exception(ctx);
	ajo_rejections_fatal(loop);
}
static JSValue ajo_timer_schedule(JSContext *ctx, JSValueConst this_value,
	int argc, JSValueConst *argv, int magic) {
	AjoLoop *loop = JS_GetContextOpaque(ctx); AjoTimer timer = {0};
	int64_t delay = 0, now; int index;
	(void)this_value;
	if (!loop) return JS_ThrowInternalError(ctx, "event loop is not installed");
	if (argc < 1 || !JS_IsFunction(ctx, argv[0])) return JS_ThrowTypeError(ctx, "timer callback must be callable");
	if (argc > 1 && JS_ToInt64(ctx, &delay, argv[1]) < 0) return JS_EXCEPTION;
	if (delay < 0) delay = 0;
	if (loop->next_id > INT64_C(9007199254740991)) return JS_ThrowInternalError(ctx, "timer id space exhausted");
	now = ajo_now(); if (now < 0) return JS_ThrowInternalError(ctx, "monotonic clock failed");
	timer.id = loop->next_id;
	timer.deadline = delay > INT64_MAX - now ? INT64_MAX : now + delay;
	timer.interval = magic ? (delay ? delay : 1) : 0;
	timer.func = JS_DupValue(ctx, argv[0]); timer.argc = argc > 2 ? argc - 2 : 0; /* Own duplicates. */
	if (timer.argc) {
		timer.argv = malloc((size_t)timer.argc * sizeof(*timer.argv));
		if (!timer.argv) { JS_FreeValue(ctx, timer.func); return JS_ThrowOutOfMemory(ctx); }
		for (index = 0; index < timer.argc; index++) timer.argv[index] = JS_DupValue(ctx, argv[index + 2]);
	}
	if (ajo_timer_push(loop, timer) < 0) {
		ajo_timer_free(loop, &timer); return JS_ThrowOutOfMemory(ctx);
	}
	loop->next_id++; return JS_NewFloat64(ctx, (double)timer.id);
}
static JSValue ajo_timer_clear(JSContext *ctx, JSValueConst this_value,
	int argc, JSValueConst *argv) {
	AjoLoop *loop = JS_GetContextOpaque(ctx); int64_t id = 0; size_t index;
	(void)this_value;
	if (!loop) return JS_UNDEFINED;
	if (argc && JS_ToInt64(ctx, &id, argv[0]) < 0) return JS_EXCEPTION;
	if (loop->active_id && id == loop->active_id) loop->active_cancelled = 1;
	for (index = 0; index < loop->timer_count; index++)
		if (loop->timers[index].id == id) {
			AjoTimer timer = ajo_timer_take(loop, index);
			ajo_timer_free(loop, &timer); break;
		}
	return JS_UNDEFINED;
}
static JSValue ajo_loop_arm(JSContext *ctx, JSValueConst callback, int64_t delay, int repeat) {
	JSValue value = JS_NewInt64(ctx, delay), result;
	JSValueConst arguments[2] = {callback, value};
	if (JS_IsException(value)) { return value; }
	result = ajo_timer_schedule(ctx, JS_UNDEFINED, 2, arguments, repeat);
	JS_FreeValue(ctx, value); return result;
}
JSValue ajo_loop_set_timeout(JSContext *ctx, JSValueConst callback, int64_t delay) {
	return ajo_loop_arm(ctx, callback, delay, 0);
}
JSValue ajo_loop_set_interval(JSContext *ctx, JSValueConst callback, int64_t delay) {
	return ajo_loop_arm(ctx, callback, delay, 1);
}
int64_t ajo_loop_now(void) { return ajo_now(); }
int ajo_loop_clear_timeout(JSContext *ctx, JSValueConst handle) {
	JSValue result = ajo_timer_clear(ctx, JS_UNDEFINED, 1, &handle);
	if (JS_IsException(result)) { return -1; }
	JS_FreeValue(ctx, result); return 0;
}
static JSValue ajo_performance_now(JSContext *ctx, JSValueConst this_value,
	int argc, JSValueConst *argv) {
	AjoLoop *loop = JS_GetContextOpaque(ctx); int64_t now = ajo_now();
	(void)this_value; (void)argc; (void)argv;
	if (!loop || now < 0) return JS_ThrowInternalError(ctx, "monotonic clock failed");
	return JS_NewFloat64(ctx, (double)(now - loop->epoch));
}
static const JSCFunctionListEntry ajo_performance_functions[] = { JS_CFUNC_DEF("now", 0, ajo_performance_now) };
static const JSCFunctionListEntry ajo_timer_functions[] = {
	JS_CFUNC_MAGIC_DEF("setTimeout", 1, ajo_timer_schedule, 0),
	JS_CFUNC_MAGIC_DEF("setInterval", 1, ajo_timer_schedule, 1),
	JS_CFUNC_DEF("clearTimeout", 1, ajo_timer_clear),
	JS_CFUNC_DEF("clearInterval", 1, ajo_timer_clear),
	JS_OBJECT_DEF("performance", ajo_performance_functions, 1, JS_PROP_WRITABLE | JS_PROP_CONFIGURABLE),
};
static void ajo_wakeup_ready(AjoLoop *loop, int fd, int events, void *opaque) {
	uint64_t value; ssize_t count;
	(void)events; (void)opaque;
	do count = read(fd, &value, sizeof(value)); while (count < 0 && errno == EINTR);
	if (count < 0 && errno != EAGAIN) loop->fatal_error = errno;
}
static void ajo_signal_ready(AjoLoop *loop, int fd, int events, void *opaque) {
	struct signalfd_siginfo signal; ssize_t count; (void)events; (void)opaque;
	for (;;) {
		do count = read(fd, &signal, sizeof(signal)); while (count < 0 && errno == EINTR);
		if (count == (ssize_t)sizeof(signal)) {
			if (!loop->draining) {
				int64_t now; loop->draining = 1;
				while (loop->shutdown_count) {
					AjoShutdown shutdown = loop->shutdown[0];
					memmove(loop->shutdown, &loop->shutdown[1], --loop->shutdown_count * sizeof(*loop->shutdown));
					shutdown.callback(shutdown.opaque);
				}
				now = ajo_now(); if (now < 0) { loop->fatal_error = errno; return; }
				loop->shutdown_deadline = loop->shutdown_ms > INT64_MAX - now ? INT64_MAX : now + loop->shutdown_ms;
			} else if (!loop->forced) { loop->forced = 1; loop->shutdown_deadline = 0; }
			continue;
		}
		if (count < 0 && errno != EAGAIN) loop->fatal_error = errno;
		return;
	}
}
AjoLoop *ajo_loop_new(JSRuntime *runtime) {
	AjoLoop *loop = calloc(1, sizeof(*loop)); sigset_t signals; const char *value; char *end; long milliseconds;
	if (!loop) return NULL;
	loop->runtime = runtime; loop->epoll_fd = loop->wake_fd = loop->signal_fd = -1; loop->shutdown_ms = 10000;
	loop->next_id = 1; loop->epoch = ajo_now();
	/* A peer that resets mid-write must surface as EPIPE, not kill the
	   process: send() passes MSG_NOSIGNAL, but sendfile() has no flag. */
	signal(SIGPIPE, SIG_IGN);
	value = getenv("AJO_SHUTDOWN_MS");
	if (value) { errno = 0; milliseconds = strtol(value, &end, 10); if (errno || *end || milliseconds < 0 || milliseconds > INT_MAX) { errno = EINVAL; ajo_loop_free(loop); return NULL; } loop->shutdown_ms = (int)milliseconds; }
	sigemptyset(&signals); sigaddset(&signals, SIGTERM); sigaddset(&signals, SIGINT);
	if (sigprocmask(SIG_BLOCK, &signals, &loop->old_mask) < 0) { ajo_loop_free(loop); return NULL; }
	loop->mask_set = 1;
	loop->epoll_fd = epoll_create1(EPOLL_CLOEXEC);
	loop->wake_fd = eventfd(0, EFD_NONBLOCK | EFD_CLOEXEC);
	loop->signal_fd = signalfd(-1, &signals, SFD_NONBLOCK | SFD_CLOEXEC);
	if (loop->epoch < 0 || loop->epoll_fd < 0 || loop->wake_fd < 0 || loop->signal_fd < 0 ||
		ajo_loop_add_fd(loop, loop->signal_fd, EPOLLIN, ajo_signal_ready, loop) < 0) { ajo_loop_free(loop); return NULL; }
	JS_SetHostPromiseRejectionTracker(runtime, ajo_rejection_tracker, loop);
	return loop;
}
void ajo_loop_free(AjoLoop *loop) {
	size_t index;
	if (!loop) return;
	JS_SetHostPromiseRejectionTracker(loop->runtime, NULL, NULL);
	for (index = 0; index < loop->timer_count; index++) ajo_timer_free(loop, &loop->timers[index]);
	for (index = 0; index < loop->rejection_count; index++) {
		JS_FreeValueRT(loop->runtime, loop->rejections[index].promise);
		JS_FreeValueRT(loop->runtime, loop->rejections[index].reason);
	}
	free(loop->timers); free(loop->watches); free(loop->rejections);
	if (loop->signal_fd >= 0) close(loop->signal_fd);
	if (loop->wake_fd >= 0) close(loop->wake_fd);
	if (loop->epoll_fd >= 0) close(loop->epoll_fd);
	if (loop->mask_set) sigprocmask(SIG_SETMASK, &loop->old_mask, NULL);
	free(loop);
}
int ajo_loop_add_fd(AjoLoop *loop, int fd, int events, AjoFdCallback *callback,
	void *opaque) {
	struct epoll_event event = { .events = (uint32_t)events, .data.fd = fd };
	AjoWatch *watches; size_t capacity;
	if (fd < 0 || !callback || (events & (EPOLLET | EPOLLONESHOT)))
		{ errno = EINVAL; return -1; }
	if (loop->watch_count == loop->watch_capacity) {
		capacity = loop->watch_capacity ? loop->watch_capacity * 2 : 8;
		if (capacity < loop->watch_capacity || capacity > SIZE_MAX / sizeof(*watches)) { errno = ENOMEM; return -1; }
		watches = realloc(loop->watches, capacity * sizeof(*watches));
		if (!watches) return -1;
		loop->watches = watches; loop->watch_capacity = capacity;
	}
	if (epoll_ctl(loop->epoll_fd, EPOLL_CTL_ADD, fd, &event) < 0) return -1;
	loop->watches[loop->watch_count++] = (AjoWatch){fd, callback, opaque};
	return 0;
}
int ajo_loop_mod_fd(AjoLoop *loop, int fd, int events) {
	struct epoll_event event = { .events = (uint32_t)events, .data.fd = fd };
	size_t index;
	if (fd < 0 || !events || (events & (EPOLLET | EPOLLONESHOT))) { errno = EINVAL; return -1; }
	for (index = 0; index < loop->watch_count; index++)
		if (loop->watches[index].fd == fd) break;
	if (index == loop->watch_count) { errno = ENOENT; return -1; }
	return epoll_ctl(loop->epoll_fd, EPOLL_CTL_MOD, fd, &event);
}
int ajo_loop_del_fd(AjoLoop *loop, int fd) {
	size_t index; int result, pending;
	for (index = 0; index < loop->watch_count; index++)
		if (loop->watches[index].fd == fd) break;
	if (index == loop->watch_count) { errno = ENOENT; return -1; }
	result = epoll_ctl(loop->epoll_fd, EPOLL_CTL_DEL, fd, NULL);
	loop->watches[index] = loop->watches[--loop->watch_count];
	/* A callback in the current epoll batch may close this fd and a fresh
	   accept may reuse its number; undelivered events for it would then fire
	   on the wrong owner. Invalidate them in place. */
	for (pending = loop->ready_index + 1; pending < loop->ready_count; pending++)
		if (loop->ready[pending].data.fd == fd) loop->ready[pending].data.fd = -1;
	return result;
}
int ajo_loop_on_shutdown(AjoLoop *loop, AjoShutdownCallback *callback, void *opaque) {
	if (!callback || loop->draining || loop->shutdown_count == AJO_SHUTDOWN_CAP) { errno = EINVAL; return -1; }
	loop->shutdown[loop->shutdown_count++] = (AjoShutdown){callback, opaque}; return 0;
}
void ajo_loop_off_shutdown(AjoLoop *loop, AjoShutdownCallback *callback, void *opaque) {
	size_t index; for (index = 0; index < loop->shutdown_count; index++) if (loop->shutdown[index].callback == callback && loop->shutdown[index].opaque == opaque) { memmove(&loop->shutdown[index], &loop->shutdown[index + 1], (--loop->shutdown_count - index) * sizeof(*loop->shutdown)); return; }
}
static int ajo_loop_has_work(AjoLoop *loop) {
	size_t index; for (index = 0; index < loop->watch_count; index++) if (loop->watches[index].fd != loop->wake_fd && loop->watches[index].fd != loop->signal_fd) { return 1; }
	return 0;
}
void ajo_loop_wakeup(AjoLoop *loop) {
	uint64_t value = 1; int saved = errno; ssize_t count;
	do count = write(loop->wake_fd, &value, sizeof(value));
	while (count < 0 && errno == EINTR);
	errno = saved;
}
void ajo_timers_install(AjoLoop *loop, JSContext *ctx) {
	JSValue global;
	if (JS_GetContextOpaque(ctx) ||
		ajo_loop_add_fd(loop, loop->wake_fd, EPOLLIN, ajo_wakeup_ready, loop) < 0) {
		JS_ThrowInternalError(ctx, "cannot install event loop"); return;
	}
	JS_SetContextOpaque(ctx, loop); global = JS_GetGlobalObject(ctx);
	if (JS_IsException(global) || JS_SetPropertyFunctionList(ctx, global,
		ajo_timer_functions, 5) < 0) {
		JS_FreeValue(ctx, global); JS_SetContextOpaque(ctx, NULL);
		ajo_loop_del_fd(loop, loop->wake_fd); return;
	}
	JS_FreeValue(ctx, global);
}
int ajo_loop_run(AjoLoop *loop, JSContext *ctx) {
	struct epoll_event ready[32]; int count, index, timeout;
	ajo_rejections_fatal(loop); /* Checks engine.c's initial job drain. */
	for (;;) {
		int64_t now = ajo_now(), wait;
		if (now < 0) return -1;
		if (loop->draining && now >= loop->shutdown_deadline) return 2;
		if (!loop->timer_count && !ajo_loop_has_work(loop)) {
			if (JS_IsJobPending(loop->runtime)) { ajo_drain_jobs(loop); continue; }
			return 0; }
		if (!loop->timer_count) timeout = -1;
		else {
			wait = loop->timers[0].deadline - now;
			timeout = wait <= 0 ? 0 : wait > INT_MAX ? INT_MAX : (int)wait;
		}
		if (loop->draining) { wait = loop->shutdown_deadline - now; if (wait < timeout || timeout < 0) timeout = wait > INT_MAX ? INT_MAX : (int)wait; }
		count = epoll_wait(loop->epoll_fd, ready, 32, timeout);
		if (count < 0) { if (errno == EINTR) continue; return -1; }
		loop->ready = ready; loop->ready_count = count;
		for (index = 0; index < count; index++) {
			size_t watch;
			loop->ready_index = index;
			if (ready[index].data.fd < 0) continue;
			for (watch = 0; watch < loop->watch_count; watch++)
				if (loop->watches[watch].fd == ready[index].data.fd) break;
			if (watch < loop->watch_count) {
				AjoFdCallback *callback = loop->watches[watch].callback;
				void *opaque = loop->watches[watch].opaque;
				callback(loop, ready[index].data.fd, (int)ready[index].events, opaque);
				ajo_drain_jobs(loop);
			}
		}
		loop->ready = NULL; loop->ready_count = 0; loop->ready_index = 0;
		if (loop->fatal_error) return -1;
		now = ajo_now(); if (now < 0) return -1;
		while (loop->timer_count && loop->timers[0].deadline <= now) {
			AjoTimer timer = ajo_timer_take(loop, 0); JSValue result; /* JS_Call borrows timer values. */
			loop->active_id = timer.id; loop->active_cancelled = 0;
			result = JS_Call(ctx, timer.func, JS_UNDEFINED, timer.argc,
				(JSValueConst *)timer.argv);
			if (JS_IsException(result)) ajo_dump_exception(ctx);
			else JS_FreeValue(ctx, result);
			ajo_drain_jobs(loop); loop->active_id = 0;
			if (timer.interval && !loop->active_cancelled) {
				timer.deadline = timer.interval > INT64_MAX - timer.deadline ?
					INT64_MAX : timer.deadline + timer.interval;
				if (ajo_timer_push(loop, timer) < 0)
					{ ajo_timer_free(loop, &timer); return -1; }
			} else ajo_timer_free(loop, &timer);
			now = ajo_now(); if (now < 0) return -1;
		}
	}
}
