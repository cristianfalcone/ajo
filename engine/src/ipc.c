#define _GNU_SOURCE 1
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include "artifact.h"
#include "modules.h"
#include "runtime.internal.h"
#include "validate.h"

static const char *ajo_ipc_code(int error) {
	switch (error) {
	case ENOENT: return "ENOENT";
	case ENXIO: return "ENXIO";
	case EAGAIN: return "EAGAIN";
	default: return "EIPC";
	}
}

static JSValue ajo_ipc_error(JSContext *ctx, int error, const char *message) {
	JSValue value = ajo_error(ctx, "IpcError", message, JS_NewString(ctx, ajo_ipc_code(error)));
	return JS_IsException(value) ? value : JS_Throw(ctx, value);
}

static JSValue ajo_ipc_write_pipe(JSContext *ctx, JSValueConst this_value,
	int argc, JSValueConst *argv) {
	const AjoRuntimeAuthority *authority = ajo_app_authority(ctx); const char *text = NULL;
	char *path = NULL; size_t length, index; int fd = -1, error; struct stat info; ssize_t count;
	JSValue result = JS_EXCEPTION;
	(void)this_value;
	/* This is the typed host-agent boundary, never an exec/spawn capability. */
	if (argc != 2 || !JS_IsString(argv[0]) || !JS_IsString(argv[1])) {
		return JS_ThrowTypeError(ctx, "writePipe requires a declared path and text");
	}
	if (ajo_string(ctx, argv[0], "pipe path", AJO_ARTIFACT_STRING_LIMIT, &path) < 0) { return JS_EXCEPTION; }
	for (index = 0; authority && index < authority->ipc_pipe_count; index++) {
		if (!strcmp(path, authority->ipc_pipes[index])) { break; }
	}
	if (!authority || index == authority->ipc_pipe_count) {
		JS_ThrowReferenceError(ctx, "pipe path is not declared"); goto done;
	}
	text = JS_ToCStringLen(ctx, &length, argv[1]);
	if (!text) { goto done; }
	if (length > PIPE_BUF) { JS_ThrowRangeError(ctx, "pipe write exceeds PIPE_BUF"); goto done; }
	fd = open(path, O_WRONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW);
	if (fd < 0) {
		error = errno;
		ajo_ipc_error(ctx, error, error == ENOENT ? "declared pipe does not exist" :
			error == ENXIO ? "declared pipe has no reader" : "cannot open declared pipe");
		goto done;
	}
	if (fstat(fd, &info) < 0) { ajo_ipc_error(ctx, errno, "cannot inspect declared pipe"); goto done; }
	if (!S_ISFIFO(info.st_mode)) { ajo_ipc_error(ctx, EINVAL, "declared pipe is not a FIFO"); goto done; }
	do { count = write(fd, text, length); } while (count < 0 && errno == EINTR);
	if (count < 0 || (size_t)count != length) {
		error = count < 0 ? errno : EIO;
		ajo_ipc_error(ctx, error, error == EAGAIN ? "declared pipe is full" : "cannot write declared pipe");
		goto done;
	}
	error = close(fd) < 0 ? errno : 0; fd = -1;
	if (error) { ajo_ipc_error(ctx, error, "cannot close declared pipe"); goto done; }
	result = JS_UNDEFINED;
done:
	if (fd >= 0) { close(fd); }
	JS_FreeCString(ctx, text); free(path); return result;
}

static int ajo_ipc_exports(JSContext *ctx, JSModuleDef *module) {
	return JS_SetModuleExport(ctx, module, "writePipe",
		JS_NewCFunction(ctx, ajo_ipc_write_pipe, "writePipe", 2));
}

JSModuleDef *ajo_ipc_module_init(JSContext *ctx, const char *name) {
	const AjoRuntimeAuthority *authority = ajo_app_authority(ctx);
	if (!authority || !authority->ipc_pipe_count) {
		JS_ThrowReferenceError(ctx, "runtime:ipc requires declared pipe paths"); return NULL;
	}
	return JS_NewCModule(ctx, name, ajo_ipc_exports);
}
