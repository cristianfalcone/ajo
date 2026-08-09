#define _GNU_SOURCE 1
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include "artifact.h"
#include "runtime_modules.h"

static int ajo_ipc_set(JSContext *ctx, JSValueConst object, const char *name,
	JSValue value) {
	return JS_DefinePropertyValueStr(ctx, object, name, value, JS_PROP_C_W_E);
} /* Consumes value. */

static const char *ajo_ipc_code(int error) {
	switch (error) {
	case ENOENT: return "ENOENT";
	case ENXIO: return "ENXIO";
	case EAGAIN: return "EAGAIN";
	default: return "EIPC";
	}
}

static JSValue ajo_ipc_error(JSContext *ctx, int error, const char *message) {
	JSValue value = JS_NewError(ctx);
	if (JS_IsException(value) || ajo_ipc_set(ctx, value, "name", JS_NewString(ctx, "IpcError")) < 0 ||
		ajo_ipc_set(ctx, value, "code", JS_NewString(ctx, ajo_ipc_code(error))) < 0 ||
		ajo_ipc_set(ctx, value, "message", JS_NewString(ctx, message)) < 0) {
		JS_FreeValue(ctx, value); return JS_EXCEPTION;
	}
	return JS_Throw(ctx, value);
}

static JSValue ajo_ipc_write_pipe(JSContext *ctx, JSValueConst this_value,
	int argc, JSValueConst *argv) {
	const AjoRuntimeAuthority *authority = ajo_app_authority(ctx); const char *path, *text;
	size_t path_length, length, index; int fd, error; struct stat info; ssize_t count;
	(void)this_value;
	/* This is the typed host-agent boundary, never an exec/spawn capability. */
	if (argc != 2 || !JS_IsString(argv[0]) || !JS_IsString(argv[1])) {
		return JS_ThrowTypeError(ctx, "writePipe requires a declared path and text");
	}
	path = JS_ToCStringLen(ctx, &path_length, argv[0]); if (!path) { return JS_EXCEPTION; }
	if (!path_length || path_length > AJO_ARTIFACT_STRING_LIMIT || memchr(path, 0, path_length)) {
		JS_FreeCString(ctx, path); return JS_ThrowTypeError(ctx, "pipe path must be 1 to 4096 bytes and contain no NUL");
	}
	for (index = 0; authority && index < authority->ipc_pipe_count; index++) {
		if (!strcmp(path, authority->ipc_pipes[index])) { break; }
	}
	if (!authority || index == authority->ipc_pipe_count) {
		JS_FreeCString(ctx, path); return JS_ThrowReferenceError(ctx, "pipe path is not declared");
	}
	text = JS_ToCStringLen(ctx, &length, argv[1]);
	if (!text) { JS_FreeCString(ctx, path); return JS_EXCEPTION; }
	if (length > PIPE_BUF) {
		JS_FreeCString(ctx, text); JS_FreeCString(ctx, path);
		return JS_ThrowRangeError(ctx, "pipe write exceeds PIPE_BUF");
	}
	fd = open(path, O_WRONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW);
	if (fd < 0) {
		error = errno; JS_FreeCString(ctx, text); JS_FreeCString(ctx, path);
		return ajo_ipc_error(ctx, error, error == ENOENT ? "declared pipe does not exist" :
			error == ENXIO ? "declared pipe has no reader" : "cannot open declared pipe");
	}
	if (fstat(fd, &info) < 0) {
		error = errno; close(fd); JS_FreeCString(ctx, text); JS_FreeCString(ctx, path);
		return ajo_ipc_error(ctx, error, "cannot inspect declared pipe");
	}
	if (!S_ISFIFO(info.st_mode)) {
		error = EINVAL; close(fd); JS_FreeCString(ctx, text); JS_FreeCString(ctx, path);
		return ajo_ipc_error(ctx, error, "declared pipe is not a FIFO");
	}
	do { count = write(fd, text, length); } while (count < 0 && errno == EINTR);
	if (count < 0 || (size_t)count != length) {
		error = count < 0 ? errno : EIO; close(fd); JS_FreeCString(ctx, text); JS_FreeCString(ctx, path);
		return ajo_ipc_error(ctx, error, error == EAGAIN ? "declared pipe is full" : "cannot write declared pipe");
	}
	if (close(fd) < 0) {
		error = errno; JS_FreeCString(ctx, text); JS_FreeCString(ctx, path);
		return ajo_ipc_error(ctx, error, "cannot close declared pipe");
	}
	JS_FreeCString(ctx, text); JS_FreeCString(ctx, path); return JS_UNDEFINED;
}

static int ajo_ipc_exports(JSContext *ctx, JSModuleDef *module) {
	return JS_SetModuleExport(ctx, module, AJO_IPC_WRITE_PIPE_EXPORT,
		JS_NewCFunction(ctx, ajo_ipc_write_pipe, AJO_IPC_WRITE_PIPE_EXPORT, 2));
}

JSModuleDef *ajo_ipc_module_init(JSContext *ctx) {
	const AjoRuntimeAuthority *authority = ajo_app_authority(ctx);
	if (!authority || !authority->ipc_pipe_count) {
		JS_ThrowReferenceError(ctx, "runtime:ipc requires declared pipe paths"); return NULL;
	}
	return JS_NewCModule(ctx, AJO_IPC_MODULE, ajo_ipc_exports);
}
