#ifndef AJO_LOOP_H
#define AJO_LOOP_H

#include <stdint.h>
#include "quickjs.h"

typedef struct AjoLoop AjoLoop;
typedef void AjoFdCallback(AjoLoop *loop, int fd, int events, void *opaque);
typedef void AjoShutdownCallback(void *opaque);

AjoLoop *ajo_loop_new(JSRuntime *runtime);
void ajo_loop_free(AjoLoop *loop);
int ajo_loop_run(AjoLoop *loop, JSContext *ctx);
int ajo_loop_add_fd(AjoLoop *loop, int fd, int events, AjoFdCallback *callback,
	void *opaque);
int ajo_loop_del_fd(AjoLoop *loop, int fd);
int ajo_loop_on_shutdown(AjoLoop *loop, AjoShutdownCallback *callback,
	void *opaque);
void ajo_loop_off_shutdown(AjoLoop *loop, AjoShutdownCallback *callback,
	void *opaque);
/* Takes the pending exception and prints it with its stack as [ajo] [error]. */
void ajo_dump_exception(JSContext *ctx);
/* Borrows callback and returns an owned timer handle or JS_EXCEPTION. */
JSValue ajo_loop_set_timeout(JSContext *ctx, JSValueConst callback, int64_t delay);
/* Borrows callback and returns an owned repeating-timer handle or JS_EXCEPTION. */
JSValue ajo_loop_set_interval(JSContext *ctx, JSValueConst callback, int64_t delay);
/* Borrows handle; returns -1 with an exception if it is not a timer id. */
int ajo_loop_clear_timeout(JSContext *ctx, JSValueConst handle);
/* Monotonic milliseconds since an arbitrary epoch; -1 if the clock fails. */
int64_t ajo_loop_now(void);
/* Changes the event mask of an fd already added; callback/opaque keep. */
int ajo_loop_mod_fd(AjoLoop *loop, int fd, int events);
void ajo_timers_install(AjoLoop *loop, JSContext *ctx);

#endif
