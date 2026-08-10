#ifndef AJO_LOOP_H
#define AJO_LOOP_H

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
void ajo_loop_dump_exception(JSContext *ctx);
void ajo_loop_wakeup(AjoLoop *loop);
void ajo_timers_install(AjoLoop *loop, JSContext *ctx);

#endif
