#define _GNU_SOURCE 1
#include <errno.h>
#include <fcntl.h>
#include <inttypes.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>
#include "filebody.h"
#include "modules.h"
typedef struct { const char *extension, *type; } AjoMime;
static const AjoMime ajo_mimes[] = {
	{"html", "text/html; charset=utf-8"}, {"css", "text/css; charset=utf-8"},
	{"js", "text/javascript; charset=utf-8"}, {"mjs", "text/javascript; charset=utf-8"},
	{"json", "application/json"}, {"svg", "image/svg+xml"}, {"png", "image/png"},
	{"jpg", "image/jpeg"}, {"jpeg", "image/jpeg"}, {"gif", "image/gif"},
	{"webp", "image/webp"}, {"ico", "image/x-icon"}, {"woff2", "font/woff2"},
	{"txt", "text/plain; charset=utf-8"}, {"wasm", "application/wasm"}, {"map", "application/json"}
};
static JSClassID ajo_file_body_class;
static void ajo_file_body_finalizer(JSRuntime *runtime, JSValueConst value) {
	AjoFileBody *body = JS_GetOpaque(value, ajo_file_body_class); (void)runtime;
	if (body) { ajo_file_body_discard(body); free(body); }
}
static const JSClassDef ajo_file_body_definition = { "AjoFileBody", ajo_file_body_finalizer, NULL, NULL, NULL };
int ajo_file_body_register(JSRuntime *runtime) {
	if (!ajo_file_body_class) { JS_NewClassID(runtime, &ajo_file_body_class); }
	return !JS_IsRegisteredClass(runtime, ajo_file_body_class) ? JS_NewClass(runtime, ajo_file_body_class, &ajo_file_body_definition) : 0; }
JSValue ajo_file_body_new(JSContext *ctx, int fd, off_t offset, size_t length) {
	AjoFileBody *body = malloc(sizeof(*body)); JSValue object;
	if (!body) { return JS_ThrowOutOfMemory(ctx); }
	*body = (AjoFileBody){fd, offset, length}; object = JS_NewObjectClass(ctx, ajo_file_body_class);
	if (JS_IsException(object) || JS_SetOpaque(object, body) < 0) { JS_FreeValue(ctx, object); free(body); return JS_EXCEPTION; }
	return object; }
AjoFileBody *ajo_file_body_get(JSValueConst value) { return JS_GetOpaque(value, ajo_file_body_class); }
void ajo_file_body_discard(AjoFileBody *body) { if (body->fd >= 0) { close(body->fd); body->fd = -1; } }
static int ajo_static_set(JSContext *ctx, JSValueConst object, const char *name, JSValue value) {
	return JS_DefinePropertyValueStr(ctx, object, name, value, JS_PROP_C_W_E); } /* Consumes value. */
static int ajo_static_put(JSContext *ctx, JSValueConst object, const char *name, JSValue *value) {
	int result = ajo_static_set(ctx, object, name, *value); *value = JS_UNDEFINED; return result; }
static int ajo_decode(char *output, const char *input) {
	while (*input) {
		if (*input != '%') *output++ = *input++;
		else {
			int high, low; if (!input[1] || !input[2]) return -1;
			high = input[1] >= '0' && input[1] <= '9' ? input[1] - '0' : (input[1] | 32) >= 'a' && (input[1] | 32) <= 'f' ? (input[1] | 32) - 'a' + 10 : -1;
			low = input[2] >= '0' && input[2] <= '9' ? input[2] - '0' : (input[2] | 32) >= 'a' && (input[2] | 32) <= 'f' ? (input[2] | 32) - 'a' + 10 : -1;
			if (high < 0 || low < 0 || !(high * 16 + low)) return -1;
			*output++ = (char)(high * 16 + low); input += 3;
		}
	}
	*output = 0; return 0; }
static const char *ajo_mime(const char *path) {
	const char *dot = strrchr(path, '.'); size_t index;
	if (dot) for (index = 0; index < sizeof(ajo_mimes) / sizeof(*ajo_mimes); index++)
		if (!strcasecmp(dot + 1, ajo_mimes[index].extension)) return ajo_mimes[index].type;
	return "application/octet-stream"; }
static JSValue ajo_header(JSContext *ctx, JSValueConst headers, const char *name) {
	JSValue value = JS_GetPropertyStr(ctx, headers, name), first;
	if (!JS_IsException(value) && JS_IsArray(value)) { first = JS_GetPropertyUint32(ctx, value, 0); JS_FreeValue(ctx, value); return first; }
	return value; }
static int ajo_etag_match(const char *text, const char *etag) {
	while (*text) {
		const char *end; size_t length; while (*text == ' ' || *text == '\t' || *text == ',') text++;
		end = strchr(text, ','); if (!end) end = text + strlen(text);
		while (end > text && (end[-1] == ' ' || end[-1] == '\t')) end--;
		if (end - text > 2 && text[0] == 'W' && text[1] == '/') text += 2;
		length = (size_t)(end - text); if ((length == 1 && *text == '*') || (strlen(etag) == length && !memcmp(text, etag, length))) return 1;
		text = *end ? end + 1 : end;
	}
	return 0; }
static int ajo_number(const char *start, const char *end, size_t *value) {
	size_t number = 0; if (start == end) return -1;
	for (; start < end; start++) { unsigned digit = (unsigned)(*start - '0'); if (digit > 9 || number > (SIZE_MAX - digit) / 10) return -1; number = number * 10 + digit; }
	*value = number; return 0; }
static int ajo_range(const char *text, size_t size, size_t *start, size_t *end) {
	const char *dash; size_t first, last;
	if (strncmp(text, "bytes=", 6) || strchr(text + 6, ',')) return 0;
	text += 6; dash = strchr(text, '-'); if (!dash || strchr(dash + 1, '-')) return 0;
	if (dash == text) {
		if (ajo_number(dash + 1, text + strlen(text), &last) < 0) return 0;
		if (!last || !size) { return 2; } *start = last >= size ? 0 : size - last; *end = size - 1; return 1;
	}
	if (ajo_number(text, dash, &first) < 0) return 0;
	if (!dash[1]) last = size ? size - 1 : 0;
	else if (ajo_number(dash + 1, text + strlen(text), &last) < 0 || last < first) return 0;
	if (first >= size) { return 2; } *start = first; *end = last >= size ? size - 1 : last; return 1; }
static char *ajo_static_fd_path(int fd) {
	char descriptor[64]; int length;
	length = snprintf(descriptor, sizeof(descriptor), "/proc/self/fd/%d", fd);
	if (length < 0 || (size_t)length >= sizeof(descriptor)) {
		errno = ENAMETOOLONG; return NULL;
	}
	return realpath(descriptor, NULL);
}
static JSValue ajo_static_request(JSContext *ctx, JSValueConst this_value, int argc,
	JSValueConst *argv, int magic, JSValueConst *data) {
	JSValue method = JS_UNDEFINED, path_value = JS_UNDEFINED, headers = JS_UNDEFINED, condition = JS_UNDEFINED;
	JSValue response = JS_NULL, output_headers = JS_UNDEFINED, body = JS_UNDEFINED; const char *root = NULL, *path = NULL, *text = NULL;
	char *decoded = NULL, *relative, *candidate = NULL, *resolved = NULL, *opened = NULL; struct stat status; struct tm time; int fd = -1, code = 200, range = 0, conditioned = 0;
	size_t root_length, start = 0, end = 0, length = 0; char modified[64], etag[80], content_range[96];
	(void)this_value; (void)magic;
	if (argc != 1 || !JS_IsObject(argv[0])) return JS_ThrowTypeError(ctx, "static handler requires a request");
	method = JS_GetPropertyStr(ctx, argv[0], "method"); path_value = JS_GetPropertyStr(ctx, argv[0], "path"); headers = JS_GetPropertyStr(ctx, argv[0], "headers");
	if (JS_IsException(method) || JS_IsException(path_value) || JS_IsException(headers)) goto exception;
	if (!JS_IsString(method) || !JS_IsString(path_value) || !JS_IsObject(headers)) goto done;
	text = JS_ToCString(ctx, method); if (!text) goto exception;
	if (strcmp(text, "GET") && strcmp(text, "HEAD")) { goto done; } JS_FreeCString(ctx, text); text = NULL;
	root = JS_ToCString(ctx, data[0]); path = JS_ToCString(ctx, path_value); if (!root || !path) goto exception;
	decoded = malloc(strlen(path) + 1); if (!decoded) goto memory; if (ajo_decode(decoded, path) < 0) goto done;
	for (relative = decoded; *relative == '/'; relative++) {}
	candidate = malloc(strlen(root) + strlen(relative) + 2); if (!candidate) goto memory; sprintf(candidate, "%s/%s", root, relative);
	resolved = realpath(candidate, NULL); if (!resolved) goto done; root_length = strlen(root);
	if (!ajo_fs_within(root, root_length, resolved)) goto done;
	fd = ajo_fs_open_static_authorized(ctx, resolved, O_RDONLY | O_NONBLOCK); if (fd < 0) goto exception;
	opened = ajo_static_fd_path(fd); if (!opened || !ajo_fs_within(root, root_length, opened)) goto done;
	free(resolved); resolved = opened; opened = NULL;
	if (fstat(fd, &status) || !S_ISREG(status.st_mode) || status.st_size < 0) goto done;
	if (!gmtime_r(&status.st_mtime, &time) || !strftime(modified, sizeof(modified), "%a, %d %b %Y %H:%M:%S GMT", &time)) goto done;
	if (snprintf(etag, sizeof(etag), "\"%jx-%jx\"", (uintmax_t)status.st_mtime, (uintmax_t)status.st_size) < 0) goto done;
	condition = ajo_header(ctx, headers, "if-none-match"); if (JS_IsException(condition)) goto exception;
	if (JS_IsString(condition)) { conditioned = 1; text = JS_ToCString(ctx, condition); if (!text) goto exception; if (ajo_etag_match(text, etag)) code = 304; JS_FreeCString(ctx, text); text = NULL; }
	JS_FreeValue(ctx, condition); condition = JS_UNDEFINED;
	/* A present If-None-Match owns the decision: If-Modified-Since is ignored. */
	if (code == 200 && !conditioned) {
		condition = ajo_header(ctx, headers, "if-modified-since"); if (JS_IsException(condition)) goto exception;
		if (JS_IsString(condition)) { char *tail; text = JS_ToCString(ctx, condition); if (!text) goto exception; memset(&time, 0, sizeof(time)); tail = strptime(text, "%a, %d %b %Y %H:%M:%S GMT", &time); if (tail && !*tail && timegm(&time) == status.st_mtime) code = 304; JS_FreeCString(ctx, text); text = NULL; }
		JS_FreeValue(ctx, condition); condition = JS_UNDEFINED;
	}
	if (code == 200) {
		/* If-Range with a stale validator forces the full 200: splicing a range
		   of the current file into a stale cached copy corrupts the resource. */
		int honor = 1;
		condition = ajo_header(ctx, headers, "if-range"); if (JS_IsException(condition)) goto exception;
		if (JS_IsString(condition)) { text = JS_ToCString(ctx, condition); if (!text) goto exception; honor = !strcmp(text, etag) || !strcmp(text, modified); JS_FreeCString(ctx, text); text = NULL; }
		JS_FreeValue(ctx, condition); condition = JS_UNDEFINED;
		if (honor) {
			condition = ajo_header(ctx, headers, "range"); if (JS_IsException(condition)) goto exception;
			if (JS_IsString(condition)) { text = JS_ToCString(ctx, condition); if (!text) goto exception; range = ajo_range(text, (size_t)status.st_size, &start, &end); JS_FreeCString(ctx, text); text = NULL; }
			JS_FreeValue(ctx, condition); condition = JS_UNDEFINED; if (range == 1) code = 206; else if (range == 2) code = 416;
		}
	}
	if (code == 200) { start = 0; end = status.st_size ? (size_t)status.st_size - 1 : 0; }
	if (code == 200 || code == 206) {
		length = status.st_size ? end - start + 1 : 0; body = ajo_file_body_new(ctx, fd, (off_t)start, length);
		if (JS_IsException(body)) { goto exception; } fd = -1;
	}
	response = JS_NewObject(ctx); output_headers = JS_NewObject(ctx); if (JS_IsException(response) || JS_IsException(output_headers)) goto exception;
	if (ajo_static_set(ctx, output_headers, "content-type", JS_NewString(ctx, ajo_mime(resolved))) < 0 ||
		ajo_static_set(ctx, output_headers, "last-modified", JS_NewString(ctx, modified)) < 0 || ajo_static_set(ctx, output_headers, "etag", JS_NewString(ctx, etag)) < 0) goto exception;
	if (code == 206) { snprintf(content_range, sizeof(content_range), "bytes %zu-%zu/%ju", start, end, (uintmax_t)status.st_size); if (ajo_static_set(ctx, output_headers, "content-range", JS_NewString(ctx, content_range)) < 0) goto exception; }
	if (code == 416) { snprintf(content_range, sizeof(content_range), "bytes */%ju", (uintmax_t)status.st_size); if (ajo_static_set(ctx, output_headers, "content-range", JS_NewString(ctx, content_range)) < 0) goto exception; }
	if (ajo_static_set(ctx, response, "status", JS_NewInt32(ctx, code)) < 0 || ajo_static_put(ctx, response, "headers", &output_headers) < 0) goto exception;
	if (!JS_IsUndefined(body) && ajo_static_put(ctx, response, "body", &body) < 0) { goto exception; } goto done;
memory:
	JS_ThrowOutOfMemory(ctx);
exception:
	JS_FreeValue(ctx, response); response = JS_EXCEPTION;
done:
	if (fd >= 0) { close(fd); } free(decoded); free(candidate); free(resolved); free(opened); JS_FreeCString(ctx, root); JS_FreeCString(ctx, path); JS_FreeCString(ctx, text);
	JS_FreeValue(ctx, method); JS_FreeValue(ctx, path_value); JS_FreeValue(ctx, headers); JS_FreeValue(ctx, condition); JS_FreeValue(ctx, output_headers); JS_FreeValue(ctx, body); return response; }
JSValue ajo_static_files(JSContext *ctx, JSValueConst this_value, int argc, JSValueConst *argv) {
	char *path = NULL, *root; JSValue value, function; int fd, saved; (void)this_value;
	if (argc != 1) return JS_ThrowTypeError(ctx, "files requires one root path");
	if (ajo_fs_path_value(ctx, argv[0], "files root", &path) < 0) { return JS_EXCEPTION; }
	fd = ajo_fs_open_static_authorized(ctx, path, O_RDONLY | O_DIRECTORY);
	if (fd < 0) { free(path); return JS_EXCEPTION; }
	root = ajo_static_fd_path(fd); saved = errno; close(fd); free(path); errno = saved;
	if (!root) return JS_ThrowInternalError(ctx, "cannot resolve static root: %s", strerror(errno));
	if (ajo_fs_require_static_authority(ctx, root) < 0) { free(root); return JS_EXCEPTION; }
	value = JS_NewString(ctx, root); free(root); if (JS_IsException(value)) return value;
	function = JS_NewCFunctionData2(ctx, ajo_static_request, "staticFiles", 1, 0, 1, (JSValueConst *)&value); JS_FreeValue(ctx, value); return function; }
