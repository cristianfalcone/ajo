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
#include "io.h"
#include "loop.h"
#include "modules.h"
#include "sha256.h"
#include "validate.h"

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
struct AjoFsWatcher {
	AjoFsModule *module; AjoFsWatcher *next; int fd, active;
	uint32_t index; JSValue callback, handle; /* Owns callback; handle is borrowed from the disposer. */
};
struct AjoFsModule {
	JSContext *ctx; AjoLoop *loop;
	AjoFsWatcher *watchers; JSValue disposers; uint32_t watcher_count;
	uint64_t temp_id; int shutdown_registered;
}; /* Owns disposers; active watchers are rooted by disposers. */

static JSClassID ajo_fs_module_class, ajo_fs_watcher_class;

static int ajo_fs_set(JSContext *ctx, JSValueConst object, const char *name,
	JSValue value) {
	return JS_DefinePropertyValueStr(ctx, object, name, value, JS_PROP_C_W_E);
} /* Consumes value. */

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

static int ajo_fs_within(const char *root, size_t root_length, const char *path) {
	return (root_length == 1 && root[0] == '/') ||
		(!strncmp(path, root, root_length) &&
		(!path[root_length] || path[root_length] == '/'));
}

/* The real path an open descriptor names, or NULL with errno. */
static char *ajo_fs_real(int fd) {
	char descriptor[32]; snprintf(descriptor, sizeof(descriptor), "/proc/self/fd/%d", fd);
	return realpath(descriptor, NULL);
}

/* Opens relative beneath the borrowed root directory descriptor; every
   non-O_PATH open is nonblocking, so a FIFO cannot stall the loop. The
   kernel confines openat2 atomically; without it, realpath plus a post-open
   check of the opened object keep the same boundary. */
int ajo_fs_open(int root, const char *relative, int flags) {
	char *base = NULL, *joined = NULL, *resolved = NULL; size_t length; int fd = -1, saved;
	if (!(flags & O_PATH)) { flags |= O_NONBLOCK; }
#ifdef SYS_openat2
	{
		AjoOpenHow how = {
			.flags = (uint64_t)(flags | O_CLOEXEC),
			.resolve = AJO_RESOLVE_BENEATH | AJO_RESOLVE_NO_MAGICLINKS,
		};
		int attempt;
		/* openat2 returns EAGAIN when a path component is renamed under the walk;
		   the rename is transient, so a bounded retry avoids a spurious failure. */
		for (attempt = 0; attempt < 5; attempt++) {
			fd = (int)syscall(SYS_openat2, root, relative, &how, sizeof(how));
			if (fd >= 0 || errno != EAGAIN) { break; }
		}
		if (fd >= 0 || (errno != ENOSYS && errno != EINVAL)) { return fd; }
	}
#endif
	base = ajo_fs_real(root); if (!base) { return -1; }
	length = strlen(base) + strlen(relative) + 2; joined = malloc(length);
	if (!joined) { errno = ENOMEM; goto done; }
	snprintf(joined, length, "%s/%s", base, relative);
	resolved = realpath(joined, NULL);
	if (!resolved) { goto done; }
	if (!ajo_fs_within(base, strlen(base), resolved)) { errno = EXDEV; goto done; }
	fd = open(resolved, flags | O_CLOEXEC); if (fd < 0) { goto done; }
	/* A component swapped between realpath and open is caught on the opened object. */
	free(resolved); resolved = ajo_fs_real(fd);
	if (!resolved || !ajo_fs_within(base, strlen(base), resolved)) {
		saved = resolved ? EXDEV : errno; close(fd); fd = -1; errno = saved;
	}
done:
	saved = errno; free(base); free(joined); free(resolved); errno = saved; return fd;
}

/* Selects the longest App root containing an absolute normalized path; the
   artifact root counts only for static reads. Borrows the App's roots. */
static const AjoFsRoot *ajo_fs_resolve(JSContext *ctx, const char *path,
	int include_artifact, const char **relative) {
	const AjoRuntimeAuthority *authority = ajo_app_authority(ctx); const AjoFsRoot *best = NULL;
	size_t count, index;
	if (!ajo_validate_absolute_path(path)) {
		JS_ThrowTypeError(ctx, "filesystem path must be absolute and normalized without '.' or '..'"); return NULL;
	}
	count = authority ? authority->fs_root_count + (include_artifact ? 1 : 0) : 0;
	for (index = 0; index < count; index++) {
		const AjoFsRoot *root = &authority->roots[index];
		if (ajo_fs_within(root->path, root->length, path) && (!best || root->length > best->length)) { best = root; }
	}
	if (!best) {
		JS_ThrowReferenceError(ctx, include_artifact ?
			"static file path is outside declared filesystem roots and artifact root" :
			"filesystem path is outside declared roots");
		return NULL;
	}
	*relative = path + best->length;
	if (**relative == '/') { (*relative)++; }
	if (!**relative) { *relative = "."; }
	return best;
}

int ajo_fs_open_authorized(JSContext *ctx, const char *path, int flags,
	int include_artifact) {
	const char *relative; const AjoFsRoot *root = ajo_fs_resolve(ctx, path, include_artifact, &relative); int fd;
	if (!root) { return -1; }
	fd = ajo_fs_open(root->fd, relative, flags);
	if (fd < 0) { JS_ThrowInternalError(ctx, "cannot resolve filesystem path within declared roots: %s", strerror(errno)); }
	return fd;
}

/* Opens the parent directory of an entry beneath a declared root; *base
   borrows path. Callers keep O_NOFOLLOW or AT_SYMLINK_NOFOLLOW on base. */
int ajo_fs_open_parent_authorized(JSContext *ctx, const char *path,
	const char *label, const char **base) {
	const AjoFsRoot *root; const char *relative, *slash; char *parent = NULL; int fd, saved;
	root = ajo_fs_resolve(ctx, path, 0, &relative);
	if (!root) { return -1; }
	if (!strcmp(relative, ".")) {
		JS_ThrowTypeError(ctx, "%s must name an entry beneath a declared root", label); return -1;
	}
	slash = strrchr(relative, '/'); *base = slash ? slash + 1 : relative;
	if (slash) {
		parent = strndup(relative, (size_t)(slash - relative));
		if (!parent) { JS_ThrowOutOfMemory(ctx); return -1; }
	}
	fd = ajo_fs_open(root->fd, parent ? parent : ".", O_RDONLY | O_DIRECTORY);
	saved = errno; free(parent);
	if (fd < 0) {
		JS_ThrowInternalError(ctx, "cannot open parent directory of %s within declared roots: %s",
			label, strerror(saved));
	}
	return fd;
}

/* Opens a runtime:fs input that must be a regular file or a directory. */
static int ajo_fs_open_kind(JSContext *ctx, JSValueConst value, int flags,
	mode_t kind, const char *operation) {
	char *path; struct stat info; int fd;
	if (ajo_fs_path_value(ctx, value, "filesystem path", &path) < 0) { return -1; }
	fd = ajo_fs_open_authorized(ctx, path, flags, 0); free(path);
	if (fd < 0) { return -1; }
	if (fstat(fd, &info) < 0) {
		JS_ThrowInternalError(ctx, "cannot inspect %s path: %s", operation, strerror(errno));
	} else if ((info.st_mode & S_IFMT) != kind) {
		JS_ThrowTypeError(ctx, "%s path must name a %s", operation, kind == S_IFDIR ? "directory" : "file");
	} else { return fd; }
	close(fd); return -1;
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
	AjoFsModule *module = JS_GetOpaque(data[0], ajo_fs_module_class);
	uint8_t *bytes = NULL; size_t limit; int fd = -1; ssize_t length; JSValue result;
	(void)this_value; (void)magic;
	if (!module || argc < 1 || argc > 2) { return JS_ThrowTypeError(ctx, "readText requires a path and optional options"); }
	if (ajo_fs_limit(ctx, argc == 2 ? argv[1] : JS_UNDEFINED, &limit) < 0) { return JS_EXCEPTION; }
	fd = ajo_fs_open_kind(ctx, argv[0], O_RDONLY, S_IFREG, "readText");
	if (fd < 0) { goto failed; }
	bytes = malloc(limit + 1);
	if (!bytes) { JS_ThrowOutOfMemory(ctx); goto failed; }
	length = ajo_read_at(fd, bytes, limit + 1, 0);
	if (length < 0) { JS_ThrowInternalError(ctx, "cannot read filesystem path: %s", strerror(errno)); goto failed; }
	if ((size_t)length > limit) { JS_ThrowRangeError(ctx, "filesystem read exceeds maxBytes"); goto failed; }
	result = JS_NewStringLen(ctx, (const char *)bytes, (size_t)length);
	free(bytes); close(fd); return result;
failed:
	free(bytes); if (fd >= 0) { close(fd); } return JS_EXCEPTION;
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

static JSValue ajo_fs_read_bytes(JSContext *ctx, JSValueConst this_value, int argc,
	JSValueConst *argv, int magic, JSValueConst *data) {
	AjoFsModule *module = JS_GetOpaque(data[0], ajo_fs_module_class);
	uint8_t *bytes = NULL; uint64_t offset, wanted; int fd = -1; ssize_t length; JSValue result;
	(void)this_value; (void)magic;
	if (!module || argc != 3) { return JS_ThrowTypeError(ctx, "readBytes requires path, offset, and length"); }
	if (ajo_fs_integer(ctx, argv[1], "offset", 9007199254740991.0, &offset) < 0 ||
		ajo_fs_integer(ctx, argv[2], "length", AJO_FS_BYTE_LIMIT, &wanted) < 0) { return JS_EXCEPTION; }
	fd = ajo_fs_open_kind(ctx, argv[0], O_RDONLY, S_IFREG, "readBytes"); if (fd < 0) { goto failed; }
	bytes = malloc((size_t)wanted + 1); if (!bytes) { JS_ThrowOutOfMemory(ctx); goto failed; }
	length = ajo_read_at(fd, bytes, (size_t)wanted, (off_t)offset);
	if (length < 0) { JS_ThrowInternalError(ctx, "cannot read filesystem range: %s", strerror(errno)); goto failed; }
	result = JS_NewUint8ArrayCopy(ctx, bytes, (size_t)length);
	free(bytes); close(fd); return result;
failed:
	free(bytes); if (fd >= 0) { close(fd); } return JS_EXCEPTION;
}

static JSValue ajo_fs_sha256_file(JSContext *ctx, JSValueConst this_value, int argc,
	JSValueConst *argv, int magic, JSValueConst *data) {
	static const char hex[] = "0123456789abcdef";
	AjoFsModule *module = JS_GetOpaque(data[0], ajo_fs_module_class); AjoSha256 sha;
	char output[65]; uint8_t bytes[AJO_FS_HASH_CHUNK], digest[32];
	int fd, index; ssize_t count; off_t offset = 0;
	(void)this_value; (void)magic;
	if (!module || argc != 1) { return JS_ThrowTypeError(ctx, "sha256File requires a path"); }
	fd = ajo_fs_open_kind(ctx, argv[0], O_RDONLY, S_IFREG, "sha256File");
	if (fd < 0) { return JS_EXCEPTION; }
	ajo_sha256_init(&sha);
	do {
		count = ajo_read_at(fd, bytes, sizeof(bytes), offset);
		if (count < 0) {
			JS_ThrowInternalError(ctx, "cannot hash filesystem path: %s", strerror(errno)); close(fd); return JS_EXCEPTION;
		}
		ajo_sha256_update(&sha, bytes, (size_t)count); offset += count;
	} while (count == (ssize_t)sizeof(bytes));
	close(fd); ajo_sha256_final(&sha, digest);
	for (index = 0; index < 32; index++) {
		output[index * 2] = hex[digest[index] >> 4];
		output[index * 2 + 1] = hex[digest[index] & 15];
	}
	output[64] = 0; return JS_NewStringLen(ctx, output, 64);
}

static JSValue ajo_fs_stat(JSContext *ctx, JSValueConst this_value, int argc,
	JSValueConst *argv, int magic, JSValueConst *data) {
	AjoFsModule *module = JS_GetOpaque(data[0], ajo_fs_module_class); char *path = NULL;
	struct stat info; const char *type; int fd = -1, saved; JSValue object;
	(void)this_value; (void)magic;
	if (!module || argc != 1) { return JS_ThrowTypeError(ctx, "stat requires a path"); }
	if (ajo_fs_path_value(ctx, argv[0], "filesystem path", &path) < 0) { return JS_EXCEPTION; }
	fd = ajo_fs_open_authorized(ctx, path, O_PATH, 0); free(path);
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
	fd = ajo_fs_open_authorized(ctx, path, O_PATH, 0); free(path);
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
	AjoFsModule *module = JS_GetOpaque(data[0], ajo_fs_module_class);
	char **names = NULL; struct dirent *entry; DIR *directory = NULL;
	size_t count = 0, index; int fd, saved; JSValue result = JS_UNDEFINED;
	(void)this_value; (void)magic;
	if (!module || argc != 1) { return JS_ThrowTypeError(ctx, "listDirectory requires a path"); }
	fd = ajo_fs_open_kind(ctx, argv[0], O_RDONLY, S_IFDIR, "listDirectory");
	if (fd < 0) { return JS_EXCEPTION; }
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
	free(names); JS_FreeValue(ctx, result); return JS_EXCEPTION;
}

static JSValue ajo_fs_make_directory(JSContext *ctx, JSValueConst this_value,
	int argc, JSValueConst *argv, int magic, JSValueConst *data) {
	AjoFsModule *module = JS_GetOpaque(data[0], ajo_fs_module_class); char *path = NULL;
	const char *base; int directory = -1, saved;
	(void)this_value; (void)magic;
	if (!module || argc != 1) { return JS_ThrowTypeError(ctx, "makeDirectory requires a path"); }
	if (ajo_fs_path_value(ctx, argv[0], "filesystem path", &path) < 0) { return JS_EXCEPTION; }
	directory = ajo_fs_open_parent_authorized(ctx, path, "makeDirectory path", &base);
	if (directory < 0) { goto failed; }
	if (mkdirat(directory, base, 0700) < 0) {
		saved = errno;
		if (saved == EEXIST) { JS_ThrowInternalError(ctx, "makeDirectory destination already exists"); }
		else { JS_ThrowInternalError(ctx, "cannot create directory: %s", strerror(saved)); }
		goto failed;
	}
	if (ajo_fsync(directory) < 0) {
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
	directory = ajo_fs_open_parent_authorized(ctx, path, "removeFile path", &base);
	if (directory < 0) { goto failed; }
	if (fstatat(directory, base, &info, AT_SYMLINK_NOFOLLOW) < 0) {
		saved = errno; JS_ThrowInternalError(ctx, "cannot inspect removeFile path: %s", strerror(saved)); goto failed;
	}
	if (!S_ISREG(info.st_mode)) { JS_ThrowTypeError(ctx, "removeFile path must name a regular file"); goto failed; }
	if (unlinkat(directory, base, 0) < 0) {
		saved = errno; JS_ThrowInternalError(ctx, "cannot remove file: %s", strerror(saved)); goto failed;
	}
	if (ajo_fsync(directory) < 0) {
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

static void ajo_fs_watcher_stop(AjoFsWatcher *watcher) {
	AjoFsModule *module; uint32_t index;
	if (!watcher || !watcher->active) { return; }
	module = watcher->module; index = watcher->index; watcher->active = 0;
	if (module && module->loop) { ajo_loop_del_fd(module->loop, watcher->fd); }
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
	if (watcher) { ajo_fs_watcher_stop(watcher); }
	return JS_UNDEFINED;
}

static void ajo_fs_ready(AjoLoop *loop, int fd, int events, void *opaque) {
	AjoFsWatcher *watcher = opaque; JSContext *ctx; JSValue callback;
	union { char bytes[4096]; struct inotify_event alignment; } buffer;
	ssize_t count; int fired = 0, ignored = 0, stopping;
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
	stopping = ignored || (events & (EPOLLERR | EPOLLHUP));
	if ((!fired && !stopping) || !watcher->active) { return; }
	ctx = watcher->module->ctx; callback = JS_DupValue(ctx, watcher->callback);
	/* A dying watch notifies once before disappearing so stale state is visible. */
	if (stopping) { ajo_fs_watcher_stop(watcher); }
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
	char proc[64]; int directory = -1, fd = -1, wd; JSValue handle = JS_UNDEFINED, disposer = JS_UNDEFINED, result = JS_UNDEFINED;
	(void)this_value; (void)magic;
	if (!module || argc != 2 || !JS_IsFunction(ctx, argv[1])) { return JS_ThrowTypeError(ctx, "watchDirectory requires a path and callback"); }
	if (module->watcher_count == AJO_FS_WATCH_LIMIT) { return JS_ThrowRangeError(ctx, "filesystem watcher limit reached"); }
	directory = ajo_fs_open_kind(ctx, argv[0], O_RDONLY | O_DIRECTORY, S_IFDIR, "watchDirectory");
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
	JS_FreeValue(ctx, result); JS_FreeValue(ctx, disposer); JS_FreeValue(ctx, handle); return JS_EXCEPTION;
}

static int ajo_fs_atomic(JSContext *ctx, AjoFsModule *module, const char *path,
	const uint8_t *bytes, size_t length) {
	const char *base; char temp[80]; int directory = -1, fd = -1, saved, attempt, published = 0;
	if (length > AJO_FS_BYTE_LIMIT) { JS_ThrowRangeError(ctx, "atomic write exceeds 8388608 bytes"); return -1; }
	directory = ajo_fs_open_parent_authorized(ctx, path, "writeAtomic path", &base);
	if (directory < 0) { return -1; }
	for (attempt = 0; attempt < 100; attempt++) {
		snprintf(temp, sizeof(temp), ".ajo-%ld-%llu-%d.tmp", (long)getpid(),
			(unsigned long long)module->temp_id++, attempt);
		fd = ajo_output_create(directory, temp, 0);
		if (fd >= 0 || errno != EEXIST) { break; }
	}
	if (fd < 0) { saved = errno; JS_ThrowInternalError(ctx, "cannot create atomic temporary file: %s", strerror(saved)); close(directory); return -1; }
	if (ajo_write_all(fd, bytes, length, -1) < 0) {
		saved = errno; JS_ThrowInternalError(ctx, "cannot write atomic temporary file: %s", strerror(saved)); goto failed;
	}
	if (ajo_fsync(fd) < 0) {
		saved = errno; JS_ThrowInternalError(ctx, "cannot sync atomic temporary file: %s", strerror(saved)); goto failed;
	}
	saved = close(fd) < 0 ? errno : 0; fd = -1;
	if (saved) { JS_ThrowInternalError(ctx, "cannot close atomic temporary file: %s", strerror(saved)); goto failed; }
	if (renameat(directory, temp, directory, base) < 0) { saved = errno; JS_ThrowInternalError(ctx, "cannot publish atomic file: %s", strerror(saved)); goto failed; }
	published = 1;
	if (ajo_fsync(directory) < 0) { saved = errno; JS_ThrowInternalError(ctx, "cannot sync atomic parent directory: %s", strerror(saved)); goto failed; }
	close(directory); return 0;
failed:
	if (fd >= 0) { close(fd); }
	if (!published) { unlinkat(directory, temp, 0); }
	close(directory); return -1;
}

static JSValue ajo_fs_write_atomic(JSContext *ctx, JSValueConst this_value, int argc,
	JSValueConst *argv, int magic, JSValueConst *data) {
	AjoFsModule *module = JS_GetOpaque(data[0], ajo_fs_module_class); char *path = NULL;
	const char *text = NULL; const uint8_t *bytes; size_t length; int result;
	(void)this_value; (void)magic;
	if (!module || argc != 2 || (!JS_IsString(argv[1]) && JS_GetTypedArrayType(argv[1]) != JS_TYPED_ARRAY_UINT8)) {
		return JS_ThrowTypeError(ctx, "writeAtomic requires a path and a string or Uint8Array");
	}
	if (ajo_fs_path_value(ctx, argv[0], "filesystem path", &path) < 0) { return JS_EXCEPTION; }
	if (JS_IsString(argv[1])) {
		text = JS_ToCStringLen(ctx, &length, argv[1]);
		bytes = (const uint8_t *)text;
	} else { bytes = JS_GetUint8Array(ctx, &length, argv[1]); }
	if (!bytes && JS_HasException(ctx)) { free(path); return JS_EXCEPTION; }
	result = ajo_fs_atomic(ctx, module, path, bytes, length);
	JS_FreeCString(ctx, text); free(path); return result < 0 ? JS_EXCEPTION : JS_UNDEFINED;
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
	directory = ajo_fs_open_parent_authorized(ctx, path, "writeBytesCreate path", &base);
	if (directory < 0) { goto failed; }
	fd = ajo_output_create(directory, base, 0);
	if (fd < 0) {
		saved = errno;
		if (saved == EEXIST) { JS_ThrowInternalError(ctx, "writeBytesCreate destination already exists"); }
		else { JS_ThrowInternalError(ctx, "cannot create file: %s", strerror(saved)); }
		goto failed;
	}
	if (ajo_write_all(fd, bytes, length, -1) < 0) {
		saved = errno; close(fd);
		JS_ThrowInternalError(ctx, "cannot write created file: %s", strerror(saved)); goto failed_created;
	}
	if (ajo_output_finish(fd, directory) < 0) {
		JS_ThrowInternalError(ctx, "cannot sync created file: %s", strerror(errno)); goto failed_created;
	}
	close(directory); free(path); return JS_UNDEFINED;
failed_created:
	/* The root cause is already the pending exception; cleanup stays secondary. */
	ajo_output_abort(directory, base);
failed:
	if (directory >= 0) { close(directory); }
	free(path); return JS_EXCEPTION;
}

static void ajo_fs_shutdown(void *opaque) {
	AjoFsModule *module = opaque; module->shutdown_registered = 0;
	while (module->watchers) { ajo_fs_watcher_stop(module->watchers); }
}

static void ajo_fs_watcher_finalizer(JSRuntime *runtime, JSValueConst value) {
	AjoFsWatcher *watcher = JS_GetOpaque(value, ajo_fs_watcher_class);
	if (!watcher) { return; }
	ajo_fs_watcher_unlink(watcher); if (watcher->fd >= 0) { close(watcher->fd); }
	JS_FreeValueRT(runtime, watcher->callback); free(watcher);
}

static void ajo_fs_module_finalizer(JSRuntime *runtime, JSValueConst value) {
	AjoFsModule *module = JS_GetOpaque(value, ajo_fs_module_class);
	if (!module) { return; }
	while (module->watchers) {
		AjoFsWatcher *watcher = module->watchers; module->watchers = watcher->next;
		JS_SetOpaque(watcher->handle, NULL); if (watcher->fd >= 0) { close(watcher->fd); }
		JS_FreeValueRT(runtime, watcher->callback); free(watcher);
	}
	JS_FreeValueRT(runtime, module->disposers); free(module);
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
	static const struct { const char *name; JSCFunctionData *call; int length; } exports[] = {
		{"readText", ajo_fs_read, 2}, {"readBytes", ajo_fs_read_bytes, 3},
		{"sha256File", ajo_fs_sha256_file, 1}, {"stat", ajo_fs_stat, 1}, {"statfs", ajo_fs_statfs, 1},
		{"listDirectory", ajo_fs_list_directory, 1}, {"makeDirectory", ajo_fs_make_directory, 1},
		{"removeFile", ajo_fs_remove_file, 1}, {"watchDirectory", ajo_fs_watch, 2},
		{"writeAtomic", ajo_fs_write_atomic, 2}, {"writeBytesCreate", ajo_fs_write_bytes_create, 2},
		{"diffPages", ajo_diff_pages, 3}, {"applyPages", ajo_apply_pages, 3},
	};
	JSValue holder = JS_GetModulePrivateValue(ctx, definition), function; size_t index;
	if (JS_IsException(holder)) { return -1; }
	for (index = 0; index < sizeof(exports) / sizeof(*exports); index++) {
		function = JS_NewCFunctionData2(ctx, exports[index].call, exports[index].name, exports[index].length, 0, 1, (JSValueConst *)&holder);
		if (JS_IsException(function) || JS_SetModuleExport(ctx, definition, exports[index].name, function) < 0) {
			JS_FreeValue(ctx, holder); return -1;
		}
	}
	JS_FreeValue(ctx, holder); return 0;
}

JSModuleDef *ajo_fs_module_init(JSContext *ctx, const char *name) {
	const AjoRuntimeAuthority *authority = ajo_app_authority(ctx); JSRuntime *runtime = JS_GetRuntime(ctx);
	AjoFsModule *state = NULL; JSModuleDef *module = NULL; JSValue holder = JS_UNDEFINED;
	if (!authority || !authority->fs_root_count) { JS_ThrowReferenceError(ctx, "runtime:fs requires declared roots"); return NULL; }
	if (!ajo_fs_module_class) { JS_NewClassID(runtime, &ajo_fs_module_class); }
	if (!ajo_fs_watcher_class) { JS_NewClassID(runtime, &ajo_fs_watcher_class); }
	if ((!JS_IsRegisteredClass(runtime, ajo_fs_module_class) && JS_NewClass(runtime, ajo_fs_module_class, &ajo_fs_module_definition) < 0) ||
		(!JS_IsRegisteredClass(runtime, ajo_fs_watcher_class) && JS_NewClass(runtime, ajo_fs_watcher_class, &ajo_fs_watcher_definition) < 0)) { return NULL; }
	state = calloc(1, sizeof(*state)); if (!state) { JS_ThrowOutOfMemory(ctx); return NULL; }
	state->disposers = JS_UNDEFINED; state->ctx = ctx; state->loop = JS_GetContextOpaque(ctx);
	state->disposers = JS_NewArray(ctx);
	if (!state->loop) { JS_ThrowInternalError(ctx, "filesystem reactor is unavailable"); goto failed; }
	if (JS_IsException(state->disposers)) { goto failed; }
	if (ajo_loop_on_shutdown(state->loop, ajo_fs_shutdown, state) < 0) { JS_ThrowInternalError(ctx, "cannot register filesystem lifecycle"); goto failed; }
	state->shutdown_registered = 1; holder = JS_NewObjectClass(ctx, ajo_fs_module_class);
	if (JS_IsException(holder) || JS_SetOpaque(holder, state) < 0) { goto failed; }
	module = JS_NewCModule(ctx, name, ajo_fs_exports);
	if (!module) { JS_SetOpaque(holder, NULL); goto failed; }
	JS_SetModulePrivateValue(ctx, module, holder); return module;
failed:
	if (state && state->shutdown_registered) { ajo_loop_off_shutdown(state->loop, ajo_fs_shutdown, state); }
	if (state) { JS_FreeValue(ctx, state->disposers); free(state); }
	JS_FreeValue(ctx, holder); return NULL;
}
