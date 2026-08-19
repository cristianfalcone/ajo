#define _GNU_SOURCE 1
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/epoll.h>
#include <sys/inotify.h>
#include <sys/stat.h>
#include <sys/statfs.h>
#include <sys/syscall.h>
#include <unistd.h>
#include "artifact.h"
#include "loop.h"
#include "modules.h"
#include "sha256.h"

#define AJO_FS_READ_DEFAULT (1024 * 1024)
/* Binary and text calls share the established 8 MiB per-call allocation bound. */
#define AJO_FS_BYTE_LIMIT (8 * 1024 * 1024)
/* Bound both native name storage and the returned JavaScript array. */
#define AJO_FS_DIRECTORY_ENTRY_LIMIT 4096
#define AJO_FS_HASH_CHUNK (64 * 1024)
#define AJO_FS_WATCH_LIMIT 64
#define AJO_FS_WATCH_MASK (IN_CREATE | IN_MODIFY | IN_CLOSE_WRITE | IN_MOVED_TO | \
	IN_DELETE | IN_ATTRIB | IN_MOVE_SELF | IN_DELETE_SELF | IN_EXCL_UNLINK)
#ifdef SYS_openat2
/* Linux openat2 ABI; kept local so the runtime does not add linux-headers. */
#define AJO_RESOLVE_NO_MAGICLINKS 0x02
#define AJO_RESOLVE_BENEATH 0x08
typedef struct { uint64_t flags, mode, resolve; } AjoOpenHow;
#endif

typedef struct AjoFsModule AjoFsModule;
typedef struct AjoFsWatcher AjoFsWatcher;
typedef struct { char *path; size_t length; int fd; } AjoFsRoot;
struct AjoFsWatcher {
	AjoFsModule *module; AjoFsWatcher *next; int fd, active;
	uint32_t index; JSValue callback, handle; /* Owns callback; handle is borrowed from the disposer. */
};
struct AjoFsModule {
	JSContext *ctx; AjoLoop *loop; AjoFsRoot *roots; size_t root_count;
	AjoFsWatcher *watchers; JSValue disposers; uint32_t watcher_count;
	uint64_t temp_id; int shutdown_registered;
}; /* Owns roots and disposers; active watchers are rooted by disposers. */

static JSClassID ajo_fs_module_class, ajo_fs_watcher_class;

static int ajo_fs_set(JSContext *ctx, JSValueConst object, const char *name,
	JSValue value) {
	return JS_DefinePropertyValueStr(ctx, object, name, value, JS_PROP_C_W_E);
} /* Consumes value. */

/* fsync can return EINTR; a durability barrier must complete, not skip. */
static int ajo_fs_fsync(int descriptor) {
	int result; do { result = fsync(descriptor); } while (result < 0 && errno == EINTR); return result;
}

static int ajo_fs_path_normalized(const char *path) {
	const char *segment, *end; size_t length;
	if (path[0] != '/' || strchr(path, '\\')) { return 0; }
	if (!path[1]) { return 1; }
	for (segment = path + 1;; segment = end + 1) {
		end = strchr(segment, '/'); length = end ? (size_t)(end - segment) : strlen(segment);
		if (!length || (length == 1 && segment[0] == '.') ||
			(length == 2 && segment[0] == '.' && segment[1] == '.')) { return 0; }
		if (!end) { return 1; }
	}
}

int ajo_fs_path_value(JSContext *ctx, JSValueConst value, const char *label,
	char **output) {
	const char *text; size_t length;
	*output = NULL;
	if (!JS_IsString(value)) { JS_ThrowTypeError(ctx, "%s must be a string", label); return -1; }
	text = JS_ToCStringLen(ctx, &length, value); if (!text) { return -1; }
	if (!length || length > AJO_ARTIFACT_STRING_LIMIT || memchr(text, 0, length)) {
		JS_FreeCString(ctx, text); JS_ThrowTypeError(ctx, "%s must be 1 to 4096 bytes and contain no NUL", label); return -1;
	}
	*output = malloc(length + 1);
	if (!*output) { JS_FreeCString(ctx, text); JS_ThrowOutOfMemory(ctx); return -1; }
	memcpy(*output, text, length + 1); JS_FreeCString(ctx, text); return 0;
}

int ajo_fs_within(const char *root, size_t root_length, const char *path) {
	return (root_length == 1 && root[0] == '/') ||
		(!strncmp(path, root, root_length) &&
		(!path[root_length] || path[root_length] == '/'));
}

static AjoFsRoot *ajo_fs_root(JSContext *ctx, AjoFsModule *module,
	const char *path, const char **relative) {
	AjoFsRoot *best = NULL; size_t index;
	if (!ajo_fs_path_normalized(path)) {
		JS_ThrowTypeError(ctx, "filesystem path must be absolute and normalized without '.' or '..'"); return NULL;
	}
	for (index = 0; index < module->root_count; index++) {
		if (ajo_fs_within(module->roots[index].path, module->roots[index].length, path) &&
			(!best || module->roots[index].length > best->length)) { best = &module->roots[index]; }
	}
	if (!best) { JS_ThrowReferenceError(ctx, "filesystem path is outside declared roots"); return NULL; }
	*relative = path + best->length;
	if (**relative == '/') { (*relative)++; }
	if (!**relative) { *relative = "."; }
	return best;
}

static int ajo_fs_open(AjoFsRoot *root, const char *relative, int flags) {
#ifdef SYS_openat2
	AjoOpenHow how = {
		.flags = (uint64_t)(flags | O_CLOEXEC),
		.resolve = AJO_RESOLVE_BENEATH | AJO_RESOLVE_NO_MAGICLINKS,
	};
	int fd, attempt;
	/* openat2 returns EAGAIN when a path component is renamed under the walk;
	   the rename is transient, so a bounded retry avoids a spurious failure. */
	for (attempt = 0; attempt < 5; attempt++) {
		fd = (int)syscall(SYS_openat2, root->fd, relative, &how, sizeof(how));
		if (fd >= 0 || errno != EAGAIN) { break; }
	}
	if (fd >= 0 || (errno != ENOSYS && errno != EINVAL)) { return fd; }
#endif
	{
		size_t length = root->length + strlen(relative) + 2;
		char *joined = malloc(length), *resolved; int fd, saved;
		if (!joined) { errno = ENOMEM; return -1; }
		snprintf(joined, length, "%s/%s", root->path, relative);
		resolved = realpath(joined, NULL); free(joined);
		if (!resolved) { return -1; }
		if (!ajo_fs_within(root->path, root->length, resolved)) { free(resolved); errno = EXDEV; return -1; }
		fd = open(resolved, flags | O_CLOEXEC); saved = errno; free(resolved); errno = saved; return fd;
	}
}

static int ajo_fs_open_path(JSContext *ctx, AjoFsModule *module, const char *path,
	int flags) {
	const char *relative; AjoFsRoot *root = ajo_fs_root(ctx, module, path, &relative); int fd;
	if (!root) { return -1; }
	fd = ajo_fs_open(root, relative, flags);
	if (fd < 0) { JS_ThrowInternalError(ctx, "cannot resolve filesystem path within declared roots: %s", strerror(errno)); }
	return fd;
}

static int ajo_fs_open_parent(JSContext *ctx, AjoFsModule *module,
	const char *path, const char *operation, const char **base) {
	AjoFsRoot *root; const char *relative, *slash, *parent_relative = ".";
	char *parent = NULL; size_t length; int fd, saved;
	root = ajo_fs_root(ctx, module, path, &relative);
	if (!root) { return -1; }
	if (!strcmp(relative, ".")) {
		JS_ThrowTypeError(ctx, "%s path must name an entry beneath a declared root", operation); return -1;
	}
	slash = strrchr(relative, '/');
	if (!slash) { *base = relative; }
	else {
		length = (size_t)(slash - relative); parent = malloc(length + 1);
		if (!parent) { JS_ThrowOutOfMemory(ctx); return -1; }
		memcpy(parent, relative, length); parent[length] = 0;
		parent_relative = parent; *base = slash + 1;
	}
	fd = ajo_fs_open(root, parent_relative, O_RDONLY | O_DIRECTORY);
	saved = errno; free(parent); errno = saved;
	if (fd < 0) {
		JS_ThrowInternalError(ctx, "cannot open %s parent directory within declared roots: %s",
			operation, strerror(saved));
	}
	return fd;
}

static const char *ajo_fs_authority_root(const AjoRuntimeAuthority *authority,
	const char *path, int include_artifact, size_t *root_length) {
	const char *best = NULL; size_t best_length = 0, index;
	if (authority) for (index = 0; index < authority->fs_root_count; index++) {
		size_t length = strlen(authority->fs_roots[index]);
		if (ajo_fs_within(authority->fs_roots[index], length, path) &&
			(!best || length > best_length)) {
			best = authority->fs_roots[index]; best_length = length;
		}
	}
	if (include_artifact && authority && authority->artifact_root) {
		size_t length = strlen(authority->artifact_root);
		if (ajo_fs_within(authority->artifact_root, length, path) &&
			(!best || length > best_length)) {
			best = authority->artifact_root; best_length = length;
		}
	}
	if (root_length) { *root_length = best_length; }
	return best;
}

int ajo_fs_require_static_authority(JSContext *ctx, const char *path) {
	if (!ajo_fs_path_normalized(path)) {
		JS_ThrowTypeError(ctx,
			"filesystem path must be absolute and normalized without '.' or '..'"); return -1;
	}
	if (!ajo_fs_authority_root(ajo_app_authority(ctx), path, 1, NULL)) {
		JS_ThrowReferenceError(ctx,
			"static file path is outside declared filesystem roots and artifact root");
		return -1;
	}
	return 0;
}

static int ajo_fs_open_authority(JSContext *ctx, const char *path, int flags,
	int include_artifact) {
	const AjoRuntimeAuthority *authority = ajo_app_authority(ctx); AjoFsRoot root = {0};
	const char *best, *relative; size_t best_length; int fd, saved;
	if (!ajo_fs_path_normalized(path)) {
		JS_ThrowTypeError(ctx, "filesystem path must be absolute and normalized without '.' or '..'"); return -1;
	}
	best = ajo_fs_authority_root(authority, path, include_artifact, &best_length);
	if (!best) {
		if (include_artifact) {
			JS_ThrowReferenceError(ctx,
				"static file path is outside declared filesystem roots and artifact root");
		} else { JS_ThrowReferenceError(ctx, "filesystem path is outside declared roots"); }
		return -1;
	}
	relative = path + best_length; if (*relative == '/') { relative++; } if (!*relative) { relative = "."; }
	root.path = (char *)best; root.length = best_length;
	root.fd = open(best, O_PATH | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW);
	if (root.fd < 0) {
		if (include_artifact) {
			JS_ThrowInternalError(ctx, "cannot open static read authority root: %s",
				strerror(errno));
		} else {
			JS_ThrowInternalError(ctx, "cannot open declared filesystem root: %s",
				strerror(errno));
		}
		return -1;
	}
	fd = ajo_fs_open(&root, relative, flags); saved = errno; close(root.fd); errno = saved;
	if (fd < 0) {
		if (include_artifact) {
			JS_ThrowInternalError(ctx,
				"cannot resolve static file path within static read authority: %s",
				strerror(errno));
		} else {
			JS_ThrowInternalError(ctx,
				"cannot resolve filesystem path within declared roots: %s",
				strerror(errno));
		}
	}
	return fd;
}

int ajo_fs_open_authorized(JSContext *ctx, const char *path, int flags) {
	return ajo_fs_open_authority(ctx, path, flags, 0);
}

int ajo_fs_open_static_authorized(JSContext *ctx, const char *path, int flags) {
	return ajo_fs_open_authority(ctx, path, flags, 1);
}

int ajo_fs_open_parent_authorized(JSContext *ctx, const char *path,
	const char **base) {
	char *parent; size_t length; int fd;
	if (!ajo_fs_path_normalized(path)) {
		JS_ThrowTypeError(ctx, "filesystem path must be absolute and normalized without '.' or '..'"); return -1;
	}
	*base = strrchr(path, '/');
	if (!*base || !(*base)[1]) { JS_ThrowTypeError(ctx, "filesystem path must name a file"); return -1; }
	length = (size_t)(*base - path); parent = malloc(length + 2);
	if (!parent) { JS_ThrowOutOfMemory(ctx); return -1; }
	if (length) { memcpy(parent, path, length); parent[length] = 0; }
	else { strcpy(parent, "/"); }
	(*base)++; fd = ajo_fs_open_authorized(ctx, parent, O_RDONLY | O_DIRECTORY);
	free(parent); return fd;
}

static int ajo_fs_limit(JSContext *ctx, JSValueConst options, size_t *limit) {
	JSValue value; double number;
	*limit = AJO_FS_READ_DEFAULT;
	if (JS_IsUndefined(options)) { return 0; }
	if (!JS_IsObject(options) || JS_IsArray(options) || JS_IsFunction(ctx, options)) {
		JS_ThrowTypeError(ctx, "readText options must be an object"); return -1;
	}
	value = JS_GetPropertyStr(ctx, options, "maxBytes");
	if (JS_IsException(value)) { return -1; }
	if (!JS_IsUndefined(value)) {
		if (!JS_IsNumber(value) || JS_ToFloat64(ctx, &number, value) < 0 ||
			!isfinite(number) || floor(number) != number || number < 0 || number > AJO_FS_BYTE_LIMIT) {
			JS_FreeValue(ctx, value);
			JS_ThrowRangeError(ctx, "maxBytes must be an integer from 0 to 8388608"); return -1;
		}
		*limit = (size_t)number;
	}
	JS_FreeValue(ctx, value); return 0;
}

static JSValue ajo_fs_read(JSContext *ctx, JSValueConst this_value, int argc,
	JSValueConst *argv, int magic, JSValueConst *data) {
	AjoFsModule *module = JS_GetOpaque(data[0], ajo_fs_module_class); char *path = NULL;
	uint8_t *bytes = NULL; size_t limit, length = 0; int fd = -1; ssize_t count; JSValue result;
	(void)this_value; (void)magic;
	if (!module || argc < 1 || argc > 2) { return JS_ThrowTypeError(ctx, "readText requires a path and optional options"); }
	if (ajo_fs_path_value(ctx, argv[0], "filesystem path", &path) < 0 ||
		ajo_fs_limit(ctx, argc == 2 ? argv[1] : JS_UNDEFINED, &limit) < 0) { goto failed; }
	fd = ajo_fs_open_path(ctx, module, path, O_RDONLY | O_NONBLOCK);
	if (fd < 0) { goto failed; }
	{
		struct stat info; int saved;
		if (fstat(fd, &info) < 0) {
			saved = errno; JS_ThrowInternalError(ctx, "cannot inspect filesystem path: %s", strerror(saved)); goto failed;
		}
		if (!S_ISREG(info.st_mode)) { JS_ThrowTypeError(ctx, "readText path must name a file"); goto failed; }
	}
	bytes = malloc(limit + 1);
	if (!bytes) { JS_ThrowOutOfMemory(ctx); goto failed; }
	while (length <= limit) {
		do { count = read(fd, bytes + length, limit + 1 - length); } while (count < 0 && errno == EINTR);
		if (count < 0) { JS_ThrowInternalError(ctx, "cannot read filesystem path: %s", strerror(errno)); goto failed; }
		if (!count) { break; }
		length += (size_t)count;
	}
	if (length > limit) { JS_ThrowRangeError(ctx, "filesystem read exceeds maxBytes"); goto failed; }
	result = JS_NewStringLen(ctx, (const char *)bytes, length);
	free(bytes); free(path); close(fd); return result;
failed:
	free(bytes); free(path); if (fd >= 0) { close(fd); } return JS_EXCEPTION;
}

static int ajo_fs_integer(JSContext *ctx, JSValueConst value, const char *name,
	double maximum, uint64_t *output) {
	double number;
	if (!JS_IsNumber(value) || JS_ToFloat64(ctx, &number, value) < 0 || !isfinite(number) ||
		floor(number) != number || number < 0 || number > maximum) {
		JS_ThrowRangeError(ctx, "%s must be a non-negative safe integer", name); return -1;
	}
	*output = (uint64_t)number; return 0;
}

static JSValue ajo_fs_read_window(JSContext *ctx, int argc, JSValueConst *argv,
	JSValueConst *data, const char *operation, int binary) {
	AjoFsModule *module = JS_GetOpaque(data[0], ajo_fs_module_class); char *path = NULL;
	uint8_t *bytes = NULL; uint64_t offset, wanted; size_t length = 0; int fd = -1; ssize_t count; JSValue result;
	if (!module || argc != 3) { return JS_ThrowTypeError(ctx, "%s requires path, offset, and length", operation); }
	if (ajo_fs_path_value(ctx, argv[0], "filesystem path", &path) < 0 ||
		ajo_fs_integer(ctx, argv[1], "offset", 9007199254740991.0, &offset) < 0 ||
		ajo_fs_integer(ctx, argv[2], "length", AJO_FS_BYTE_LIMIT, &wanted) < 0) { goto failed; }
	fd = ajo_fs_open_path(ctx, module, path, O_RDONLY | O_NONBLOCK); if (fd < 0) { goto failed; }
	{
		struct stat info; int saved;
		if (fstat(fd, &info) < 0) {
			saved = errno; JS_ThrowInternalError(ctx, "cannot inspect filesystem path: %s", strerror(saved)); goto failed;
		}
		if (!S_ISREG(info.st_mode)) { JS_ThrowTypeError(ctx, "%s path must name a file", operation); goto failed; }
	}
	bytes = malloc((size_t)wanted + 1); if (!bytes) { JS_ThrowOutOfMemory(ctx); goto failed; }
	while (length < (size_t)wanted) {
		do { count = pread(fd, bytes + length, (size_t)wanted - length, (off_t)(offset + length)); } while (count < 0 && errno == EINTR);
		if (count < 0) { JS_ThrowInternalError(ctx, "cannot read filesystem range: %s", strerror(errno)); goto failed; }
		if (!count) { break; }
		length += (size_t)count;
	}
	result = binary ? JS_NewUint8ArrayCopy(ctx, bytes, length) :
		JS_NewStringLen(ctx, (const char *)bytes, length);
	free(bytes); free(path); close(fd); return result;
failed:
	free(bytes); free(path); if (fd >= 0) { close(fd); } return JS_EXCEPTION;
}

static JSValue ajo_fs_read_range(JSContext *ctx, JSValueConst this_value, int argc,
	JSValueConst *argv, int magic, JSValueConst *data) {
	(void)this_value; (void)magic;
	return ajo_fs_read_window(ctx, argc, argv, data, "readRange", 0);
}

static JSValue ajo_fs_read_bytes(JSContext *ctx, JSValueConst this_value, int argc,
	JSValueConst *argv, int magic, JSValueConst *data) {
	(void)this_value; (void)magic;
	return ajo_fs_read_window(ctx, argc, argv, data, "readBytes", 1);
}

static JSValue ajo_fs_sha256_file(JSContext *ctx, JSValueConst this_value, int argc,
	JSValueConst *argv, int magic, JSValueConst *data) {
	static const char hex[] = "0123456789abcdef";
	AjoFsModule *module = JS_GetOpaque(data[0], ajo_fs_module_class); AjoSha256 sha;
	char *path = NULL, output[65]; uint8_t bytes[AJO_FS_HASH_CHUNK], digest[32];
	int fd = -1, saved, index; ssize_t count;
	(void)this_value; (void)magic;
	if (!module || argc != 1) { return JS_ThrowTypeError(ctx, "sha256File requires a path"); }
	if (ajo_fs_path_value(ctx, argv[0], "filesystem path", &path) < 0) { return JS_EXCEPTION; }
	fd = ajo_fs_open_path(ctx, module, path, O_RDONLY | O_NONBLOCK);
	if (fd < 0) { goto failed; }
	{
		struct stat info;
		if (fstat(fd, &info) < 0) {
			saved = errno; JS_ThrowInternalError(ctx, "cannot inspect filesystem path: %s", strerror(saved)); goto failed;
		}
		if (!S_ISREG(info.st_mode)) { JS_ThrowTypeError(ctx, "sha256File path must name a file"); goto failed; }
	}
	ajo_sha256_init(&sha);
	for (;;) {
		do { count = read(fd, bytes, sizeof(bytes)); } while (count < 0 && errno == EINTR);
		if (count < 0) {
			saved = errno; JS_ThrowInternalError(ctx, "cannot hash filesystem path: %s", strerror(saved)); goto failed;
		}
		if (!count) { break; }
		ajo_sha256_update(&sha, bytes, (size_t)count);
	}
	ajo_sha256_final(&sha, digest);
	for (index = 0; index < 32; index++) {
		output[index * 2] = hex[digest[index] >> 4];
		output[index * 2 + 1] = hex[digest[index] & 15];
	}
	output[64] = 0; free(path); close(fd); return JS_NewStringLen(ctx, output, 64);
failed:
	free(path); if (fd >= 0) { close(fd); } return JS_EXCEPTION;
}

static JSValue ajo_fs_stat(JSContext *ctx, JSValueConst this_value, int argc,
	JSValueConst *argv, int magic, JSValueConst *data) {
	AjoFsModule *module = JS_GetOpaque(data[0], ajo_fs_module_class); char *path = NULL;
	struct stat info; const char *type; int fd = -1, saved; JSValue object;
	(void)this_value; (void)magic;
	if (!module || argc != 1) { return JS_ThrowTypeError(ctx, "stat requires a path"); }
	if (ajo_fs_path_value(ctx, argv[0], "filesystem path", &path) < 0) { return JS_EXCEPTION; }
	fd = ajo_fs_open_path(ctx, module, path, O_PATH); free(path);
	if (fd < 0) { return JS_EXCEPTION; }
	if (fstat(fd, &info) < 0) {
		saved = errno; close(fd); return JS_ThrowInternalError(ctx, "cannot stat filesystem path: %s", strerror(saved));
	}
	close(fd); type = S_ISREG(info.st_mode) ? "file" : S_ISDIR(info.st_mode) ? "directory" :
		S_ISFIFO(info.st_mode) ? "fifo" : "other";
	object = JS_NewObject(ctx);
	if (JS_IsException(object) || ajo_fs_set(ctx, object, "size", JS_NewInt64(ctx, info.st_size)) < 0 ||
		ajo_fs_set(ctx, object, "mtime", JS_NewFloat64(ctx, (double)info.st_mtim.tv_sec +
			(double)info.st_mtim.tv_nsec / 1000000000.0)) < 0 ||
		ajo_fs_set(ctx, object, "type", JS_NewString(ctx, type)) < 0) {
		JS_FreeValue(ctx, object); return JS_EXCEPTION;
	}
	return object;
}

static JSValue ajo_fs_statfs(JSContext *ctx, JSValueConst this_value, int argc,
	JSValueConst *argv, int magic, JSValueConst *data) {
	AjoFsModule *module = JS_GetOpaque(data[0], ajo_fs_module_class); char *path = NULL;
	struct statfs info; int fd = -1, saved; JSValue object; double block;
	(void)this_value; (void)magic;
	if (!module || argc != 1) { return JS_ThrowTypeError(ctx, "statfs requires a path"); }
	if (ajo_fs_path_value(ctx, argv[0], "filesystem path", &path) < 0) { return JS_EXCEPTION; }
	fd = ajo_fs_open_path(ctx, module, path, O_PATH); free(path);
	if (fd < 0) { return JS_EXCEPTION; }
	if (fstatfs(fd, &info) < 0) {
		saved = errno; close(fd); return JS_ThrowInternalError(ctx, "cannot statfs filesystem path: %s", strerror(saved));
	}
	close(fd); block = info.f_bsize > 0 ? (double)info.f_bsize : 1;
	object = JS_NewObject(ctx);
	if (JS_IsException(object) || ajo_fs_set(ctx, object, "totalBytes",
		JS_NewFloat64(ctx, block * (double)info.f_blocks)) < 0 ||
		ajo_fs_set(ctx, object, "freeBytes", JS_NewFloat64(ctx, block * (double)info.f_bavail)) < 0) {
		JS_FreeValue(ctx, object); return JS_EXCEPTION;
	}
	return object;
}

static int ajo_fs_name_compare(const void *left, const void *right) {
	return strcmp(*(const char *const *)left, *(const char *const *)right);
}

static JSValue ajo_fs_list_directory(JSContext *ctx, JSValueConst this_value,
	int argc, JSValueConst *argv, int magic, JSValueConst *data) {
	AjoFsModule *module = JS_GetOpaque(data[0], ajo_fs_module_class); char *path = NULL;
	char **names = NULL; struct dirent *entry; DIR *directory = NULL; struct stat info;
	size_t count = 0, index; int fd = -1, saved; JSValue result = JS_UNDEFINED;
	(void)this_value; (void)magic;
	if (!module || argc != 1) { return JS_ThrowTypeError(ctx, "listDirectory requires a path"); }
	if (ajo_fs_path_value(ctx, argv[0], "filesystem path", &path) < 0) { return JS_EXCEPTION; }
	fd = ajo_fs_open_path(ctx, module, path, O_RDONLY | O_NONBLOCK); free(path); path = NULL;
	if (fd < 0) { goto failed; }
	if (fstat(fd, &info) < 0) {
		saved = errno; JS_ThrowInternalError(ctx, "cannot inspect listDirectory path: %s", strerror(saved)); goto failed;
	}
	if (!S_ISDIR(info.st_mode)) { JS_ThrowTypeError(ctx, "listDirectory path must name a directory"); goto failed; }
	directory = fdopendir(fd);
	if (!directory) {
		saved = errno; JS_ThrowInternalError(ctx, "cannot open directory stream: %s", strerror(saved)); goto failed;
	}
	fd = -1; names = calloc(AJO_FS_DIRECTORY_ENTRY_LIMIT, sizeof(*names));
	if (!names) { JS_ThrowOutOfMemory(ctx); goto failed; }
	for (;;) {
		errno = 0; entry = readdir(directory);
		if (!entry) {
			if (errno) {
				saved = errno; JS_ThrowInternalError(ctx, "cannot read directory entries: %s", strerror(saved)); goto failed;
			}
			break;
		}
		if (!strcmp(entry->d_name, ".") || !strcmp(entry->d_name, "..")) { continue; }
		if (count == AJO_FS_DIRECTORY_ENTRY_LIMIT) {
			JS_ThrowRangeError(ctx, "directory contains more than 4096 entries"); goto failed;
		}
		names[count] = strdup(entry->d_name);
		if (!names[count]) { JS_ThrowOutOfMemory(ctx); goto failed; }
		count++;
	}
	if (closedir(directory) < 0) {
		saved = errno; directory = NULL;
		JS_ThrowInternalError(ctx, "cannot close directory stream: %s", strerror(saved)); goto failed;
	}
	directory = NULL; qsort(names, count, sizeof(*names), ajo_fs_name_compare);
	result = JS_NewArray(ctx); if (JS_IsException(result)) { goto failed; }
	for (index = 0; index < count; index++) {
		JSValue name = JS_NewString(ctx, names[index]);
		if (JS_IsException(name) || JS_SetPropertyUint32(ctx, result, (uint32_t)index, name) < 0) {
			goto failed;
		}
	}
	for (index = 0; index < count; index++) { free(names[index]); }
	free(names); return result;
failed:
	if (directory) { closedir(directory); } if (fd >= 0) { close(fd); }
	for (index = 0; index < count; index++) { free(names[index]); }
	free(names); free(path); JS_FreeValue(ctx, result); return JS_EXCEPTION;
}

static JSValue ajo_fs_make_directory(JSContext *ctx, JSValueConst this_value,
	int argc, JSValueConst *argv, int magic, JSValueConst *data) {
	AjoFsModule *module = JS_GetOpaque(data[0], ajo_fs_module_class); char *path = NULL;
	const char *base; int directory = -1, saved;
	(void)this_value; (void)magic;
	if (!module || argc != 1) { return JS_ThrowTypeError(ctx, "makeDirectory requires a path"); }
	if (ajo_fs_path_value(ctx, argv[0], "filesystem path", &path) < 0) { return JS_EXCEPTION; }
	directory = ajo_fs_open_parent(ctx, module, path, "makeDirectory", &base);
	if (directory < 0) { goto failed; }
	if (mkdirat(directory, base, 0700) < 0) {
		saved = errno;
		if (saved == EEXIST) { JS_ThrowInternalError(ctx, "makeDirectory destination already exists"); }
		else { JS_ThrowInternalError(ctx, "cannot create directory: %s", strerror(saved)); }
		goto failed;
	}
	if (ajo_fs_fsync(directory) < 0) {
		saved = errno; JS_ThrowInternalError(ctx, "cannot sync makeDirectory parent directory: %s", strerror(saved)); goto failed;
	}
	close(directory); free(path); return JS_UNDEFINED;
failed:
	if (directory >= 0) { close(directory); } free(path); return JS_EXCEPTION;
}

static JSValue ajo_fs_remove_file(JSContext *ctx, JSValueConst this_value,
	int argc, JSValueConst *argv, int magic, JSValueConst *data) {
	AjoFsModule *module = JS_GetOpaque(data[0], ajo_fs_module_class); char *path = NULL;
	const char *base; struct stat info; int directory = -1, saved;
	(void)this_value; (void)magic;
	if (!module || argc != 1) { return JS_ThrowTypeError(ctx, "removeFile requires a path"); }
	if (ajo_fs_path_value(ctx, argv[0], "filesystem path", &path) < 0) { return JS_EXCEPTION; }
	directory = ajo_fs_open_parent(ctx, module, path, "removeFile", &base);
	if (directory < 0) { goto failed; }
	if (fstatat(directory, base, &info, AT_SYMLINK_NOFOLLOW) < 0) {
		saved = errno; JS_ThrowInternalError(ctx, "cannot inspect removeFile path: %s", strerror(saved)); goto failed;
	}
	if (!S_ISREG(info.st_mode)) { JS_ThrowTypeError(ctx, "removeFile path must name a regular file"); goto failed; }
	if (unlinkat(directory, base, 0) < 0) {
		saved = errno; JS_ThrowInternalError(ctx, "cannot remove file: %s", strerror(saved)); goto failed;
	}
	if (ajo_fs_fsync(directory) < 0) {
		saved = errno; JS_ThrowInternalError(ctx, "cannot sync removeFile parent directory: %s", strerror(saved)); goto failed;
	}
	close(directory); free(path); return JS_UNDEFINED;
failed:
	if (directory >= 0) { close(directory); } free(path); return JS_EXCEPTION;
}

static void ajo_fs_watcher_unlink(AjoFsWatcher *watcher) {
	AjoFsWatcher **link;
	if (!watcher->module) { return; }
	for (link = &watcher->module->watchers; *link && *link != watcher; link = &(*link)->next) {}
	if (*link) { *link = watcher->next; }
	watcher->next = NULL;
}

static void ajo_fs_watcher_stop(AjoFsWatcher *watcher, int remove_loop) {
	AjoFsModule *module; uint32_t index;
	if (!watcher || !watcher->active) { return; }
	module = watcher->module; index = watcher->index; watcher->active = 0;
	if (remove_loop && module && module->loop) { ajo_loop_del_fd(module->loop, watcher->fd); }
	close(watcher->fd); watcher->fd = -1; ajo_fs_watcher_unlink(watcher);
	if (module && module->watcher_count) { module->watcher_count--; }
	JS_SetOpaque(watcher->handle, NULL); JS_FreeValue(module->ctx, watcher->callback); free(watcher);
	JS_SetPropertyUint32(module->ctx, module->disposers, index, JS_UNDEFINED);
}

static uint32_t ajo_fs_watcher_index(AjoFsModule *module) {
	uint32_t index; AjoFsWatcher *watcher;
	for (index = 0; index < AJO_FS_WATCH_LIMIT; index++) {
		for (watcher = module->watchers; watcher && watcher->index != index;
			watcher = watcher->next) {}
		if (!watcher) { return index; }
	}
	return AJO_FS_WATCH_LIMIT;
}

static JSValue ajo_fs_dispose(JSContext *ctx, JSValueConst this_value, int argc,
	JSValueConst *argv, int magic, JSValueConst *data) {
	AjoFsWatcher *watcher = JS_GetOpaque(data[0], ajo_fs_watcher_class);
	(void)ctx; (void)this_value; (void)argc; (void)argv; (void)magic;
	if (watcher) { ajo_fs_watcher_stop(watcher, 1); }
	return JS_UNDEFINED;
}

static void ajo_fs_ready(AjoLoop *loop, int fd, int events, void *opaque) {
	AjoFsWatcher *watcher = opaque; JSContext *ctx; JSValue callback;
	union { char bytes[4096]; struct inotify_event alignment; } buffer;
	ssize_t count; int fired = 0, ignored = 0;
	(void)loop;
	for (;;) {
		do { count = read(fd, buffer.bytes, sizeof(buffer.bytes)); } while (count < 0 && errno == EINTR);
		if (count > 0) {
			char *at; fired = 1;
			for (at = buffer.bytes; at + sizeof(struct inotify_event) <= buffer.bytes + count;) {
				struct inotify_event *event = (struct inotify_event *)at;
				if (event->mask & IN_IGNORED) { ignored = 1; }
				at += sizeof(*event) + event->len;
			}
			continue;
		}
		if (count < 0 && errno != EAGAIN) { ignored = 1; }
		break;
	}
	if (!fired || !watcher->active) {
		if ((ignored || (events & (EPOLLERR | EPOLLHUP))) && watcher->active) {
			/* The watch is dying (the directory was removed or moved). Signal
			   the callback once before stopping so the app is not left serving
			   stale state with no notification. */
			JSContext *dying_ctx = watcher->module->ctx;
			JSValue dying_callback = JS_DupValue(dying_ctx, watcher->callback), result;
			ajo_fs_watcher_stop(watcher, 1);
			result = JS_Call(dying_ctx, dying_callback, JS_UNDEFINED, 0, NULL);
			if (JS_IsException(result)) { ajo_loop_dump_exception(dying_ctx); } else { JS_FreeValue(dying_ctx, result); }
			JS_FreeValue(dying_ctx, dying_callback);
		}
		return;
	}
	ctx = watcher->module->ctx; callback = JS_DupValue(ctx, watcher->callback);
	if (ignored || (events & (EPOLLERR | EPOLLHUP))) { ajo_fs_watcher_stop(watcher, 1); }
	{
		JSValue result = JS_Call(ctx, callback, JS_UNDEFINED, 0, NULL);
		if (JS_IsException(result)) { ajo_loop_dump_exception(ctx); }
		else { JS_FreeValue(ctx, result); }
	}
	JS_FreeValue(ctx, callback);
}

static JSValue ajo_fs_watch(JSContext *ctx, JSValueConst this_value, int argc,
	JSValueConst *argv, int magic, JSValueConst *data) {
	AjoFsModule *module = JS_GetOpaque(data[0], ajo_fs_module_class); AjoFsWatcher *watcher = NULL;
	char *path = NULL, proc[64]; int directory = -1, fd = -1, wd; JSValue handle = JS_UNDEFINED, disposer = JS_UNDEFINED, result = JS_UNDEFINED;
	(void)this_value; (void)magic;
	if (!module || argc != 2 || !JS_IsFunction(ctx, argv[1])) { return JS_ThrowTypeError(ctx, "watchDirectory requires a path and callback"); }
	if (module->watcher_count == AJO_FS_WATCH_LIMIT) { return JS_ThrowRangeError(ctx, "filesystem watcher limit reached"); }
	if (ajo_fs_path_value(ctx, argv[0], "filesystem path", &path) < 0) { goto failed; }
	directory = ajo_fs_open_path(ctx, module, path, O_RDONLY | O_DIRECTORY | O_NONBLOCK); free(path); path = NULL;
	if (directory < 0) { goto failed; }
	fd = inotify_init1(IN_NONBLOCK | IN_CLOEXEC);
	if (fd < 0) { JS_ThrowInternalError(ctx, "cannot create directory watcher: %s", strerror(errno)); goto failed; }
	snprintf(proc, sizeof(proc), "/proc/self/fd/%d", directory);
	wd = inotify_add_watch(fd, proc, AJO_FS_WATCH_MASK); close(directory); directory = -1;
	if (wd < 0) { JS_ThrowInternalError(ctx, "cannot watch directory: %s", strerror(errno)); goto failed; }
	watcher = calloc(1, sizeof(*watcher)); if (!watcher) { JS_ThrowOutOfMemory(ctx); goto failed; }
	watcher->module = module; watcher->fd = fd; watcher->active = 1;
	watcher->index = ajo_fs_watcher_index(module); watcher->callback = JS_DupValue(ctx, argv[1]); fd = -1;
	handle = JS_NewObjectClass(ctx, ajo_fs_watcher_class);
	if (JS_IsException(handle) || JS_SetOpaque(handle, watcher) < 0) { goto failed; }
	watcher->handle = handle;
	disposer = JS_NewCFunctionData2(ctx, ajo_fs_dispose, "dispose", 0, 0, 1, (JSValueConst *)&handle);
	if (JS_IsException(disposer)) { goto failed; }
	result = JS_DupValue(ctx, disposer);
	if (JS_SetPropertyUint32(ctx, module->disposers, watcher->index, disposer) < 0 ||
		ajo_loop_add_fd(module->loop, watcher->fd, EPOLLIN, ajo_fs_ready, watcher) < 0) {
		disposer = JS_UNDEFINED; goto failed;
	}
	disposer = JS_UNDEFINED; watcher->next = module->watchers; module->watchers = watcher;
	module->watcher_count++;
	JS_FreeValue(ctx, handle); return result;
failed:
	if (watcher) {
		if (!JS_IsException(handle)) { JS_SetOpaque(handle, NULL); }
		JS_FreeValue(ctx, watcher->callback);
		if (watcher->fd >= 0) { close(watcher->fd); }
		JS_SetPropertyUint32(ctx, module->disposers, watcher->index, JS_UNDEFINED); free(watcher);
	}
	if (directory >= 0) { close(directory); } if (fd >= 0) { close(fd); }
	free(path); JS_FreeValue(ctx, result); JS_FreeValue(ctx, disposer); JS_FreeValue(ctx, handle); return JS_EXCEPTION;
}

static int ajo_fs_write_full(int fd, const uint8_t *bytes, size_t length) {
	size_t offset = 0; ssize_t count; int saved;
	while (offset < length) {
		do { count = write(fd, bytes + offset, length - offset); } while (count < 0 && errno == EINTR);
		if (count <= 0) { saved = count < 0 ? errno : EIO; errno = saved; return -1; }
		offset += (size_t)count;
	}
	return 0;
}

static int ajo_fs_atomic(JSContext *ctx, AjoFsModule *module, const char *path,
	const uint8_t *bytes, size_t length) {
	char *parent = NULL; const char *base; size_t parent_length;
	char temp[80]; int directory = -1, fd = -1, saved, attempt, published = 0;
	if (length > AJO_FS_BYTE_LIMIT) { JS_ThrowRangeError(ctx, "atomic write exceeds 8388608 bytes"); goto failed; }
	base = strrchr(path, '/');
	if (!base || !base[1]) { JS_ThrowTypeError(ctx, "atomic write path must name a file"); goto failed; }
	parent_length = (size_t)(base - path); parent = malloc(parent_length + 2);
	if (!parent) { JS_ThrowOutOfMemory(ctx); goto failed; }
	if (parent_length) { memcpy(parent, path, parent_length); parent[parent_length] = 0; }
	else { strcpy(parent, "/"); }
	directory = ajo_fs_open_path(ctx, module, parent, O_RDONLY | O_DIRECTORY); free(parent); parent = NULL;
	if (directory < 0) { goto failed; }
	for (attempt = 0; attempt < 100; attempt++) {
		snprintf(temp, sizeof(temp), ".ajo-%ld-%llu-%d.tmp", (long)getpid(),
			(unsigned long long)module->temp_id++, attempt);
		fd = openat(directory, temp, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0600);
		if (fd >= 0 || errno != EEXIST) { break; }
	}
	if (fd < 0) { saved = errno; JS_ThrowInternalError(ctx, "cannot create atomic temporary file: %s", strerror(saved)); goto failed; }
	if (ajo_fs_write_full(fd, bytes, length) < 0) {
		saved = errno; JS_ThrowInternalError(ctx, "cannot write atomic temporary file: %s", strerror(saved)); goto failed_temp;
	}
	if (ajo_fs_fsync(fd) < 0) {
		saved = errno; close(fd); fd = -1;
		JS_ThrowInternalError(ctx, "cannot sync atomic temporary file: %s", strerror(saved)); goto failed_temp;
	}
	if (close(fd) < 0) {
		saved = errno; fd = -1;
		JS_ThrowInternalError(ctx, "cannot close atomic temporary file: %s", strerror(saved)); goto failed_temp;
	}
	fd = -1;
	if (renameat(directory, temp, directory, base + 1) < 0) { saved = errno; JS_ThrowInternalError(ctx, "cannot publish atomic file: %s", strerror(saved)); goto failed_temp; }
	published = 1;
	if (ajo_fs_fsync(directory) < 0) { saved = errno; JS_ThrowInternalError(ctx, "cannot sync atomic parent directory: %s", strerror(saved)); goto failed_temp; }
	close(directory); return 0;
failed_temp:
	if (fd >= 0) { close(fd); }
	if (!published) { unlinkat(directory, temp, 0); }
failed:
	if (directory >= 0) { close(directory); } free(parent); return -1;
}

static JSValue ajo_fs_write_atomic(JSContext *ctx, JSValueConst this_value, int argc,
	JSValueConst *argv, int magic, JSValueConst *data) {
	AjoFsModule *module = JS_GetOpaque(data[0], ajo_fs_module_class); char *path = NULL;
	const char *text = NULL; size_t length; int result;
	(void)this_value; (void)magic;
	if (!module || argc != 2 || !JS_IsString(argv[1])) { return JS_ThrowTypeError(ctx, "writeAtomic requires a path and text"); }
	if (ajo_fs_path_value(ctx, argv[0], "filesystem path", &path) < 0) { return JS_EXCEPTION; }
	text = JS_ToCStringLen(ctx, &length, argv[1]);
	if (!text) { free(path); return JS_EXCEPTION; }
	result = ajo_fs_atomic(ctx, module, path, (const uint8_t *)text, length);
	JS_FreeCString(ctx, text); free(path); return result < 0 ? JS_EXCEPTION : JS_UNDEFINED;
}

static JSValue ajo_fs_write_bytes_atomic(JSContext *ctx, JSValueConst this_value,
	int argc, JSValueConst *argv, int magic, JSValueConst *data) {
	AjoFsModule *module = JS_GetOpaque(data[0], ajo_fs_module_class); char *path = NULL;
	const uint8_t *bytes; size_t length; int result;
	(void)this_value; (void)magic;
	if (!module || argc != 2 || JS_GetTypedArrayType(argv[1]) != JS_TYPED_ARRAY_UINT8) {
		return JS_ThrowTypeError(ctx, "writeBytesAtomic requires a path and Uint8Array");
	}
	if (ajo_fs_path_value(ctx, argv[0], "filesystem path", &path) < 0) { return JS_EXCEPTION; }
	bytes = JS_GetUint8Array(ctx, &length, argv[1]);
	if (!bytes && JS_HasException(ctx)) { free(path); return JS_EXCEPTION; }
	result = ajo_fs_atomic(ctx, module, path, bytes, length);
	free(path); return result < 0 ? JS_EXCEPTION : JS_UNDEFINED;
}

static JSValue ajo_fs_write_bytes_create(JSContext *ctx, JSValueConst this_value,
	int argc, JSValueConst *argv, int magic, JSValueConst *data) {
	AjoFsModule *module = JS_GetOpaque(data[0], ajo_fs_module_class); char *path = NULL;
	const char *base; const uint8_t *bytes; size_t length;
	int directory = -1, fd = -1, saved;
	(void)this_value; (void)magic;
	if (!module || argc != 2 || JS_GetTypedArrayType(argv[1]) != JS_TYPED_ARRAY_UINT8) {
		return JS_ThrowTypeError(ctx, "writeBytesCreate requires a path and Uint8Array");
	}
	if (ajo_fs_path_value(ctx, argv[0], "filesystem path", &path) < 0) { return JS_EXCEPTION; }
	bytes = JS_GetUint8Array(ctx, &length, argv[1]);
	if (!bytes && JS_HasException(ctx)) { goto failed; }
	if (length > AJO_FS_BYTE_LIMIT) {
		JS_ThrowRangeError(ctx, "create write exceeds 8388608 bytes"); goto failed;
	}
	directory = ajo_fs_open_parent(ctx, module, path, "writeBytesCreate", &base);
	if (directory < 0) { goto failed; }
	fd = openat(directory, base, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0600);
	if (fd < 0) {
		saved = errno;
		if (saved == EEXIST) { JS_ThrowInternalError(ctx, "writeBytesCreate destination already exists"); }
		else { JS_ThrowInternalError(ctx, "cannot create file: %s", strerror(saved)); }
		goto failed;
	}
	if (ajo_fs_write_full(fd, bytes, length) < 0) {
		saved = errno; JS_ThrowInternalError(ctx, "cannot write created file: %s", strerror(saved)); goto failed_created;
	}
	if (ajo_fs_fsync(fd) < 0) {
		saved = errno; JS_ThrowInternalError(ctx, "cannot sync created file: %s", strerror(saved)); goto failed_created;
	}
	if (close(fd) < 0) {
		saved = errno; fd = -1;
		JS_ThrowInternalError(ctx, "cannot close created file: %s", strerror(saved)); goto failed_created;
	}
	fd = -1;
	if (ajo_fs_fsync(directory) < 0) {
		saved = errno; JS_ThrowInternalError(ctx, "cannot sync writeBytesCreate parent directory: %s", strerror(saved)); goto failed_created;
	}
	close(directory); free(path); return JS_UNDEFINED;
failed_created:
	if (fd >= 0) { close(fd); fd = -1; }
	/* The root cause (write/sync/close failure) is already the pending
	   exception; a cleanup failure is secondary and must not replace it. */
	if (unlinkat(directory, base, 0) < 0) {
		if (!JS_HasException(ctx)) { JS_ThrowInternalError(ctx, "cannot remove partial created file: %s", strerror(errno)); }
	} else if (ajo_fs_fsync(directory) < 0) {
		if (!JS_HasException(ctx)) { JS_ThrowInternalError(ctx, "cannot sync removal of partial created file: %s", strerror(errno)); }
	}
failed:
	if (fd >= 0) { close(fd); } if (directory >= 0) { close(directory); }
	free(path); return JS_EXCEPTION;
}

static void ajo_fs_shutdown(void *opaque) {
	AjoFsModule *module = opaque; module->shutdown_registered = 0;
	while (module->watchers) { ajo_fs_watcher_stop(module->watchers, 1); }
}

static void ajo_fs_watcher_finalizer(JSRuntime *runtime, JSValueConst value) {
	AjoFsWatcher *watcher = JS_GetOpaque(value, ajo_fs_watcher_class);
	if (!watcher) { return; }
	ajo_fs_watcher_unlink(watcher); if (watcher->fd >= 0) { close(watcher->fd); }
	JS_FreeValueRT(runtime, watcher->callback); free(watcher);
}

static void ajo_fs_module_finalizer(JSRuntime *runtime, JSValueConst value) {
	AjoFsModule *module = JS_GetOpaque(value, ajo_fs_module_class); size_t index;
	if (!module) { return; }
	while (module->watchers) {
		AjoFsWatcher *watcher = module->watchers; module->watchers = watcher->next;
		JS_SetOpaque(watcher->handle, NULL); if (watcher->fd >= 0) { close(watcher->fd); }
		JS_FreeValueRT(runtime, watcher->callback); free(watcher);
	}
	for (index = 0; index < module->root_count; index++) { close(module->roots[index].fd); free(module->roots[index].path); }
	free(module->roots); JS_FreeValueRT(runtime, module->disposers); free(module);
}

static void ajo_fs_module_mark(JSRuntime *runtime, JSValueConst value,
	JS_MarkFunc *mark) {
	AjoFsModule *module = JS_GetOpaque(value, ajo_fs_module_class);
	if (module) { JS_MarkValue(runtime, module->disposers, mark); }
}

static const JSClassDef ajo_fs_module_definition = {
	"AjoFsModule", ajo_fs_module_finalizer, ajo_fs_module_mark, NULL, NULL
};
static const JSClassDef ajo_fs_watcher_definition = {
	"AjoFsWatcher", ajo_fs_watcher_finalizer, NULL, NULL, NULL
};

static int ajo_fs_exports(JSContext *ctx, JSModuleDef *definition) {
	JSValue holder = JS_GetModulePrivateValue(ctx, definition), functions[15]; size_t index;
	static const char *const names[] = {
		AJO_FS_READ_TEXT_EXPORT, AJO_FS_READ_RANGE_EXPORT, AJO_FS_READ_BYTES_EXPORT,
		AJO_FS_SHA256_FILE_EXPORT, AJO_FS_STAT_EXPORT, AJO_FS_STATFS_EXPORT,
		AJO_FS_LIST_DIRECTORY_EXPORT, AJO_FS_MAKE_DIRECTORY_EXPORT, AJO_FS_REMOVE_FILE_EXPORT,
		AJO_FS_WATCH_DIRECTORY_EXPORT, AJO_FS_WRITE_ATOMIC_EXPORT, AJO_FS_WRITE_BYTES_ATOMIC_EXPORT,
		AJO_FS_WRITE_BYTES_CREATE_EXPORT,
		AJO_FS_DIFF_PAGES_EXPORT, AJO_FS_APPLY_PAGES_EXPORT,
	};
	JSCFunctionData *calls[] = { ajo_fs_read, ajo_fs_read_range, ajo_fs_read_bytes,
		ajo_fs_sha256_file, ajo_fs_stat, ajo_fs_statfs, ajo_fs_list_directory,
		ajo_fs_make_directory, ajo_fs_remove_file, ajo_fs_watch,
		ajo_fs_write_atomic, ajo_fs_write_bytes_atomic, ajo_fs_write_bytes_create,
		ajo_diff_pages, ajo_apply_pages };
	int lengths[] = {2, 3, 3, 1, 1, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3};
	if (JS_IsException(holder)) { return -1; }
	for (index = 0; index < 15; index++) { functions[index] = JS_UNDEFINED; }
	for (index = 0; index < 15; index++) {
		functions[index] = JS_NewCFunctionData2(ctx, calls[index], names[index], lengths[index], 0, 1, (JSValueConst *)&holder);
		if (JS_IsException(functions[index]) || JS_SetModuleExport(ctx, definition, names[index], functions[index]) < 0) { goto failed; }
		functions[index] = JS_UNDEFINED;
	}
	JS_FreeValue(ctx, holder); return 0;
failed:
	for (index = 0; index < 15; index++) { JS_FreeValue(ctx, functions[index]); }
	JS_FreeValue(ctx, holder); return -1;
}

JSModuleDef *ajo_fs_module_init(JSContext *ctx) {
	const AjoRuntimeAuthority *authority = ajo_app_authority(ctx); JSRuntime *runtime = JS_GetRuntime(ctx);
	AjoFsModule *state = NULL; JSModuleDef *module = NULL; JSValue holder = JS_UNDEFINED; size_t index;
	if (!authority || !authority->fs_root_count) { JS_ThrowReferenceError(ctx, "runtime:fs requires declared roots"); return NULL; }
	if (!ajo_fs_module_class) { JS_NewClassID(runtime, &ajo_fs_module_class); }
	if (!ajo_fs_watcher_class) { JS_NewClassID(runtime, &ajo_fs_watcher_class); }
	if ((!JS_IsRegisteredClass(runtime, ajo_fs_module_class) && JS_NewClass(runtime, ajo_fs_module_class, &ajo_fs_module_definition) < 0) ||
		(!JS_IsRegisteredClass(runtime, ajo_fs_watcher_class) && JS_NewClass(runtime, ajo_fs_watcher_class, &ajo_fs_watcher_definition) < 0)) { return NULL; }
	state = calloc(1, sizeof(*state)); if (!state) { JS_ThrowOutOfMemory(ctx); return NULL; }
	state->disposers = JS_UNDEFINED; state->ctx = ctx; state->loop = JS_GetContextOpaque(ctx);
	state->root_count = authority->fs_root_count; state->disposers = JS_NewArray(ctx);
	state->roots = calloc(state->root_count, sizeof(*state->roots));
	if (!state->loop) { JS_ThrowInternalError(ctx, "filesystem reactor is unavailable"); goto failed; }
	if (JS_IsException(state->disposers)) { goto failed; }
	if (!state->roots) { JS_ThrowOutOfMemory(ctx); goto failed; }
	for (index = 0; index < state->root_count; index++) { state->roots[index].fd = -1; }
	for (index = 0; index < state->root_count; index++) {
		state->roots[index].path = strdup(authority->fs_roots[index]);
		if (!state->roots[index].path) { JS_ThrowOutOfMemory(ctx); goto failed; }
		state->roots[index].length = strlen(authority->fs_roots[index]);
		state->roots[index].fd = open(authority->fs_roots[index], O_PATH | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW);
		if (state->roots[index].fd < 0) {
			JS_ThrowInternalError(ctx, "cannot open declared filesystem root: %s", strerror(errno)); goto failed;
		}
	}
	if (ajo_loop_on_shutdown(state->loop, ajo_fs_shutdown, state) < 0) { JS_ThrowInternalError(ctx, "cannot register filesystem lifecycle"); goto failed; }
	state->shutdown_registered = 1; holder = JS_NewObjectClass(ctx, ajo_fs_module_class);
	if (JS_IsException(holder) || JS_SetOpaque(holder, state) < 0) { goto failed; }
	module = JS_NewCModule(ctx, AJO_FS_MODULE, ajo_fs_exports);
	if (!module) { JS_SetOpaque(holder, NULL); goto failed; }
	JS_SetModulePrivateValue(ctx, module, holder); return module;
failed:
	if (state && state->shutdown_registered) { ajo_loop_off_shutdown(state->loop, ajo_fs_shutdown, state); }
	if (state) {
		for (index = 0; index < state->root_count; index++) {
			if (state->roots && state->roots[index].fd >= 0) { close(state->roots[index].fd); }
			if (state->roots) { free(state->roots[index].path); }
		}
		free(state->roots); JS_FreeValue(ctx, state->disposers); free(state);
	}
	JS_FreeValue(ctx, holder); return NULL;
}
