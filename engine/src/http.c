#define _GNU_SOURCE 1
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <netdb.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/epoll.h>
#include <sys/sendfile.h>
#include <sys/socket.h>
#include <unistd.h>
#include "filebody.h"
#include "loop.h"
#include "modules.h"
#define AJO_HTTP_HEAD_CAP 16384
#define AJO_HTTP_HEADER_CAP 100
#define AJO_HTTP_CHUNK_LINE_CAP 8192
#define AJO_HTTP_DRAIN_CAP (1024 * 1024)
#define AJO_HTTP_SSE_CAP (256 * 1024)
#define AJO_HTTP_FILE_PASS (256 * 1024)
#define AJO_HTTP_FILE_CHUNK 16384
#define AJO_HTTP_IDLE_MS 60000
#define AJO_HTTP_REQUEST_MS 300000
#define AJO_HTTP_SWEEP_MAX_MS 10000
typedef enum { AJO_READ_HEAD, AJO_READ_BODY, AJO_HANDLER, AJO_WRITE, AJO_STREAM } AjoHttpState;
typedef enum { AJO_BODY_NONE, AJO_BODY_LENGTH, AJO_BODY_CHUNKED } AjoBodyKind;
typedef enum { AJO_CHUNK_SIZE, AJO_CHUNK_DATA, AJO_CHUNK_CRLF, AJO_CHUNK_TRAILER } AjoChunkState;
typedef struct AjoHttpServer AjoHttpServer;
typedef struct AjoHttpConnection AjoHttpConnection;
typedef struct { char *name, *value; } AjoHeader;
typedef struct { uint8_t *data; size_t length, capacity; } AjoBuffer;
struct AjoHttpServer {
	AjoLoop *loop; JSContext *ctx; int fd, closing, reserve_fd;
	int64_t idle_ms, request_ms, warned_at; JSValue handler, ref, sweep;
	AjoHttpConnection *connections; }; /* Owns handler/ref/sweep and nonnegative reserve_fd. */
struct AjoHttpConnection {
	AjoHttpServer *server; AjoHttpConnection *next; int fd, watching;
	int64_t active_at, request_at;
	AjoHttpState state; AjoBodyKind body_kind; AjoChunkState chunk_state;
	int close_after, head_method, response_ready, body_called, body_done, streaming, writer_closed;
	char remote[NI_MAXHOST], head[AJO_HTTP_HEAD_CAP + 1]; size_t head_length, body_expected, body_seen, chunk_left, body_limit;
	uint8_t *body, *write; size_t body_length, body_capacity, write_length, write_offset;
	int file_fd, file_fallback; off_t file_offset; size_t file_remaining;
	JSValue ref, request, pending, settled[2], body_promise, body_resolve, body_reject;
	JSValue stream_open, stream_writer, stream_resolve; }; /* Owns every JSValue and nonnegative file_fd. */
static JSClassID ajo_http_ref_class; static const JSClassDef ajo_http_ref_definition = { "AjoHttpRef", NULL, NULL, NULL, NULL };
static void ajo_connection_ready(AjoLoop *, int, int, void *);
static void ajo_connection_close(AjoHttpConnection *connection); static int ajo_connection_drive(AjoHttpConnection *connection); static void ajo_server_stop(void *opaque);
static int ajo_buffer_add(AjoBuffer *buffer, const void *data, size_t length) {
	size_t capacity; uint8_t *bytes;
	if (length > SIZE_MAX - buffer->length) return -1;
	if (buffer->length + length > buffer->capacity) {
		capacity = buffer->capacity ? buffer->capacity : 256;
		while (capacity < buffer->length + length) { if (capacity > SIZE_MAX / 2) { capacity = buffer->length + length; break; } capacity *= 2; }
		bytes = realloc(buffer->data, capacity); if (!bytes) return -1;
		buffer->data = bytes; buffer->capacity = capacity;
	}
	memcpy(buffer->data + buffer->length, data, length); buffer->length += length;
	return 0; }
static int ajo_buffer_text(AjoBuffer *buffer, const char *text) { return ajo_buffer_add(buffer, text, strlen(text)); }
static int ajo_token_char(unsigned char byte) { return byte > 32 && byte < 127 && !strchr("()<>@,;:\\\"/[]?={}\t", byte); }
static int ajo_token(const char *text) {
	const unsigned char *at = (const unsigned char *)text; if (!*at) return 0;
	while (*at) if (!ajo_token_char(*at++)) return 0;
	return 1; }
static int ajo_has_token(const char *value, const char *wanted) {
	while (*value) {
		const char *end; size_t length; while (*value == ' ' || *value == '\t' || *value == ',') value++;
		end = strchr(value, ','); if (!end) end = value + strlen(value);
		while (end > value && (end[-1] == ' ' || end[-1] == '\t')) { end--; } length = (size_t)(end - value);
		if (strlen(wanted) == length && !strncasecmp(value, wanted, length)) return 1;
		value = *end ? end + 1 : end;
	}
	return 0; }
static int ajo_set(JSContext *ctx, JSValueConst object, const char *name, JSValue value) {
	return JS_DefinePropertyValueStr(ctx, object, name, value, JS_PROP_C_W_E); } /* Consumes value. */
static int ajo_put(JSContext *ctx, JSValueConst object, const char *name, JSValue *value) {
	int result = ajo_set(ctx, object, name, *value); *value = JS_UNDEFINED; return result; }
/* watching holds the registered epoll mask (0 = unwatched). Drives with an
   unchanged mask are the common case in the read loops, so they cost no
   syscall; a real change is one EPOLL_CTL_MOD, not a del+add pair. */
static int ajo_watch(AjoHttpConnection *connection, int events) {
	AjoLoop *loop = connection->server->loop;
	if (events == connection->watching) { return 0; }
	if (!events) {
		if (ajo_loop_del_fd(loop, connection->fd) < 0) { return -1; }
	} else if (!connection->watching) {
		if (ajo_loop_add_fd(loop, connection->fd, events, ajo_connection_ready, connection) < 0) return -1;
	} else if (ajo_loop_mod_fd(loop, connection->fd, events) < 0) { return -1; }
	connection->watching = events; return 0; }
static void ajo_server_sweep_stop(AjoHttpServer *server) {
	if (JS_IsUndefined(server->sweep)) { return; }
	if (ajo_loop_clear_timeout(server->ctx, server->sweep) < 0) ajo_loop_dump_exception(server->ctx);
	JS_FreeValue(server->ctx, server->sweep); server->sweep = JS_UNDEFINED; }
static void ajo_server_free(AjoHttpServer *server) {
	ajo_loop_off_shutdown(server->loop, ajo_server_stop, server);
	if (server->fd >= 0) { ajo_loop_del_fd(server->loop, server->fd); close(server->fd); }
	if (server->reserve_fd >= 0) { close(server->reserve_fd); }
	ajo_server_sweep_stop(server);
	JS_SetOpaque(server->ref, NULL); JS_FreeValue(server->ctx, server->ref); JS_FreeValue(server->ctx, server->handler); free(server); }
static void ajo_request_free(AjoHttpConnection *connection) {
	JSContext *ctx = connection->server->ctx; int index;
	JS_FreeValue(ctx, connection->request); JS_FreeValue(ctx, connection->pending); for (index = 0; index < 2; index++) JS_FreeValue(ctx, connection->settled[index]);
	JS_FreeValue(ctx, connection->body_promise); JS_FreeValue(ctx, connection->body_resolve); JS_FreeValue(ctx, connection->body_reject);
	JS_FreeValue(ctx, connection->stream_open); JS_FreeValue(ctx, connection->stream_writer); JS_FreeValue(ctx, connection->stream_resolve);
	connection->request = connection->pending = connection->settled[0] = connection->settled[1] = JS_UNDEFINED;
	connection->body_promise = connection->body_resolve = connection->body_reject = JS_UNDEFINED;
	connection->stream_open = connection->stream_writer = connection->stream_resolve = JS_UNDEFINED;
	free(connection->body); connection->body = NULL; connection->body_length = connection->body_capacity = 0; }
static void ajo_connection_file_close(AjoHttpConnection *connection) {
	if (connection->file_fd >= 0) { close(connection->file_fd); connection->file_fd = -1; }
	connection->file_offset = 0; connection->file_remaining = 0; }
static int ajo_connection_file_write(AjoHttpConnection *connection) {
	size_t passed = 0;
	while (connection->file_remaining && passed < AJO_HTTP_FILE_PASS) {
		size_t amount = connection->file_remaining;
		ssize_t count;
		if (amount > AJO_HTTP_FILE_PASS - passed) { amount = AJO_HTTP_FILE_PASS - passed; }
		if (!connection->file_fallback) {
			count = sendfile(connection->fd, connection->file_fd, &connection->file_offset, amount);
			if (count > 0) { connection->file_remaining -= (size_t)count; passed += (size_t)count; continue; }
			if (count < 0 && errno == EINTR) { continue; }
			if (count < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) { return 0; }
			if (count < 0 && (errno == EINVAL || errno == ENOSYS)) { connection->file_fallback = 1; continue; }
			return -1;
		} else {
			uint8_t bytes[AJO_HTTP_FILE_CHUNK]; size_t offset = 0;
			if (amount > sizeof(bytes)) { amount = sizeof(bytes); }
			count = pread(connection->file_fd, bytes, amount, connection->file_offset);
			if (count < 0 && errno == EINTR) { continue; } if (count <= 0) { return -1; }
			while (offset < (size_t)count) {
				ssize_t written = send(connection->fd, bytes + offset, (size_t)count - offset, MSG_NOSIGNAL);
				if (written > 0) { offset += (size_t)written; connection->file_offset += written;
					connection->file_remaining -= (size_t)written; passed += (size_t)written; continue; }
				if (written < 0 && errno == EINTR) { continue; }
				if (written < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) { return 0; }
				return -1;
			}
		}
	}
	return !connection->file_remaining; }
static void ajo_connection_close(AjoHttpConnection *connection) {
	AjoHttpServer *server = connection->server; AjoHttpConnection **link; JSValue result;
	if (!JS_IsUndefined(connection->stream_resolve)) {
		JSValue resolve = connection->stream_resolve; connection->stream_resolve = JS_UNDEFINED;
		result = JS_Call(server->ctx, resolve, JS_UNDEFINED, 0, NULL);
		if (JS_IsException(result)) ajo_loop_dump_exception(server->ctx); else JS_FreeValue(server->ctx, result);
		JS_FreeValue(server->ctx, resolve);
	}
	if (connection->watching) { ajo_loop_del_fd(server->loop, connection->fd); } close(connection->fd); ajo_connection_file_close(connection); JS_SetOpaque(connection->ref, NULL); ajo_request_free(connection);
	JS_FreeValue(server->ctx, connection->ref); free(connection->write);
	for (link = &server->connections; *link != connection; link = &(*link)->next) {}
	*link = connection->next; free(connection);
	if (server->closing && !server->connections) ajo_server_free(server); }
static const char *ajo_reason(int status) {
	switch (status) {
	case 200: return "OK"; case 204: return "No Content"; case 206: return "Partial Content"; case 304: return "Not Modified";
	case 400: return "Bad Request"; case 408: return "Request Timeout";
	case 413: return "Payload Too Large"; case 431: return "Request Header Fields Too Large";
	case 416: return "Range Not Satisfiable"; case 500: return "Internal Server Error"; default: return "Response";
	} }
static int ajo_hard_error(AjoHttpConnection *connection, int status) {
	AjoBuffer output = {0}; char line[128]; const char *reason = ajo_reason(status);
	int count = snprintf(line, sizeof(line), "HTTP/1.1 %d %s\r\nConnection: close\r\nContent-Length: %zu\r\n\r\n",
		status, reason, strlen(reason));
	ajo_connection_file_close(connection); free(connection->write); connection->write = NULL; if (count < 0 || (size_t)count >= sizeof(line) || ajo_buffer_add(&output, line, (size_t)count) < 0 ||
		ajo_buffer_text(&output, reason) < 0) { free(output.data); return -1; }
	connection->write = output.data; connection->write_length = output.length; connection->write_offset = 0;
	connection->close_after = connection->response_ready = 1; connection->state = AJO_WRITE; return 0; }
static JSValue ajo_http_error(JSContext *ctx, int status) {
	JSValue error = JS_NewError(ctx);
	if (JS_IsException(error) || ajo_set(ctx, error, "name", JS_NewString(ctx, "AjoHttpError")) < 0 ||
		ajo_set(ctx, error, "message", JS_NewString(ctx, ajo_reason(status))) < 0 ||
		ajo_set(ctx, error, "status", JS_NewInt32(ctx, status)) < 0) {
		JS_FreeValue(ctx, error); return JS_EXCEPTION;
	}
	return error; }
static void ajo_body_reject(AjoHttpConnection *connection, int status) {
	JSContext *ctx = connection->server->ctx; JSValue error, result;
	connection->close_after = connection->body_done = 1; connection->state = AJO_HANDLER; error = ajo_http_error(ctx, status);
	if (JS_IsException(error)) error = JS_GetException(ctx);
	result = JS_Call(ctx, connection->body_reject, JS_UNDEFINED, 1, (JSValueConst *)&error);
	if (JS_IsException(result)) { ajo_loop_dump_exception(ctx); } else { JS_FreeValue(ctx, result); } JS_FreeValue(ctx, error);
	if (connection->response_ready) connection->state = AJO_WRITE; }
static int ajo_body_add(AjoHttpConnection *connection, const uint8_t *bytes, size_t length) {
	uint8_t *body; size_t capacity;
	if (length > SIZE_MAX - connection->body_seen) { ajo_body_reject(connection, 413); return -1; }
	connection->body_seen += length;
	if (!connection->body_called) {
		if (connection->body_seen > AJO_HTTP_DRAIN_CAP) {
			connection->close_after = connection->body_done = 1; if (connection->response_ready) { connection->state = AJO_WRITE; } return -1;
		}
		return 0;
	}
	if (connection->body_seen > connection->body_limit) { ajo_body_reject(connection, 413); return -1; }
	if (length > SIZE_MAX - connection->body_length) { ajo_body_reject(connection, 413); return -1; }
	if (connection->body_length + length > connection->body_capacity) {
		capacity = connection->body_capacity ? connection->body_capacity : 256;
		while (capacity < connection->body_length + length) {
			if (capacity > SIZE_MAX / 2) { capacity = connection->body_length + length; break; } capacity *= 2;
		}
		body = realloc(connection->body, capacity); if (!body) { ajo_body_reject(connection, 500); return -1; }
		connection->body = body; connection->body_capacity = capacity;
	}
	memcpy(connection->body + connection->body_length, bytes, length); connection->body_length += length;
	return 0; }
static void ajo_body_complete(AjoHttpConnection *connection) {
	JSContext *ctx = connection->server->ctx; JSValue bytes, result;
	connection->body_done = 1; connection->state = AJO_HANDLER;
	if (connection->body_called) {
		bytes = JS_NewUint8ArrayCopy(ctx, connection->body, connection->body_length);
		if (JS_IsException(bytes)) { ajo_loop_dump_exception(ctx); ajo_body_reject(connection, 500); }
		else {
			result = JS_Call(ctx, connection->body_resolve, JS_UNDEFINED, 1, (JSValueConst *)&bytes);
			if (JS_IsException(result)) { ajo_loop_dump_exception(ctx); } else { JS_FreeValue(ctx, result); } JS_FreeValue(ctx, bytes);
		}
	}
	if (connection->response_ready) connection->state = AJO_WRITE; }
static ssize_t ajo_crlf(const char *bytes, size_t length) {
	size_t index;
	for (index = 0; index + 1 < length; index++) if (bytes[index] == '\r' && bytes[index + 1] == '\n') return (ssize_t)index;
	return -1; }
static void ajo_consume(AjoHttpConnection *connection, size_t length) {
	memmove(connection->head, connection->head + length, connection->head_length - length); connection->head_length -= length; }
static int ajo_body_drive(AjoHttpConnection *connection) {
	while (connection->state == AJO_READ_BODY) {
		if (connection->body_kind == AJO_BODY_LENGTH) {
			size_t left = connection->body_expected - connection->body_seen;
			size_t take = connection->head_length < left ? connection->head_length : left;
			if (take && ajo_body_add(connection, (uint8_t *)connection->head, take) < 0) return 0;
			ajo_consume(connection, take);
			if (connection->body_seen == connection->body_expected) ajo_body_complete(connection);
			else return 0;
		} else if (connection->chunk_state == AJO_CHUNK_SIZE) {
			ssize_t end = ajo_crlf(connection->head, connection->head_length); size_t index, size = 0;
			if (end < 0) { if (connection->head_length > AJO_HTTP_CHUNK_LINE_CAP) goto malformed; return 0; }
			if (!end || (size_t)end > AJO_HTTP_CHUNK_LINE_CAP) goto malformed;
			for (index = 0; index < (size_t)end && connection->head[index] != ';'; index++) {
				int digit = connection->head[index] >= '0' && connection->head[index] <= '9' ? connection->head[index] - '0' :
					connection->head[index] >= 'a' && connection->head[index] <= 'f' ? connection->head[index] - 'a' + 10 :
					connection->head[index] >= 'A' && connection->head[index] <= 'F' ? connection->head[index] - 'A' + 10 : -1;
				if (digit < 0 || size > (SIZE_MAX - (size_t)digit) / 16) goto malformed;
				size = size * 16 + (size_t)digit;
			}
			if (!index) goto malformed;
			ajo_consume(connection, (size_t)end + 2); connection->chunk_left = size;
			connection->chunk_state = size ? AJO_CHUNK_DATA : AJO_CHUNK_TRAILER;
		} else if (connection->chunk_state == AJO_CHUNK_DATA) {
			size_t take = connection->head_length < connection->chunk_left ? connection->head_length : connection->chunk_left;
			if (take && ajo_body_add(connection, (uint8_t *)connection->head, take) < 0) return 0;
			ajo_consume(connection, take); connection->chunk_left -= take;
			if (connection->chunk_left) { return 0; } connection->chunk_state = AJO_CHUNK_CRLF;
		} else if (connection->chunk_state == AJO_CHUNK_CRLF) {
			if (connection->head_length < 2) return 0;
			if (connection->head[0] != '\r' || connection->head[1] != '\n') goto malformed;
			ajo_consume(connection, 2); connection->chunk_state = AJO_CHUNK_SIZE;
		} else {
			ssize_t end = ajo_crlf(connection->head, connection->head_length);
			if (end < 0) { if (connection->head_length == AJO_HTTP_HEAD_CAP) goto malformed; return 0; }
			ajo_consume(connection, (size_t)end + 2);
			if (!end) ajo_body_complete(connection);
		}
	}
	return 0;
malformed:
	if (connection->body_called) ajo_body_reject(connection, 400);
	else if (ajo_hard_error(connection, 400) < 0) return -1;
	return 0; }
static JSValue ajo_request_body(JSContext *ctx, JSValueConst this_value, int argc,
	JSValueConst *argv, int magic, JSValueConst *data) {
	AjoHttpConnection *connection = JS_GetOpaque(data[0], ajo_http_ref_class);
	double limit; JSValue functions[2] = { JS_UNDEFINED, JS_UNDEFINED }, promise;
	(void)this_value; (void)magic;
	if (!connection) return JS_ThrowInternalError(ctx, "request is no longer active");
	if (argc != 1 || !JS_IsNumber(argv[0]) || JS_ToFloat64(ctx, &limit, argv[0]) < 0 ||
		!isfinite(limit) || limit < 1 || limit > INT32_MAX || floor(limit) != limit)
		return JS_ThrowRangeError(ctx, "body limit must be a positive int32");
	if (!JS_IsUndefined(connection->body_promise)) return JS_DupValue(ctx, connection->body_promise);
	promise = JS_NewPromiseCapability(ctx, functions); /* Returns owned promise/functions. */
	if (JS_IsException(promise)) return promise;
	connection->body_promise = JS_DupValue(ctx, promise); connection->body_resolve = functions[0];
	connection->body_reject = functions[1]; connection->body_called = 1; connection->body_limit = (size_t)limit;
	if (connection->body_kind == AJO_BODY_LENGTH && connection->body_expected > connection->body_limit)
		ajo_body_reject(connection, 413);
	else if (connection->body_done) ajo_body_complete(connection);
	else { connection->state = AJO_READ_BODY; if (ajo_body_drive(connection) < 0 || ajo_connection_drive(connection) < 0) ajo_connection_close(connection); }
	return promise; }
static JSValue ajo_sse_send(JSContext *ctx, JSValueConst this_value, int argc,
	JSValueConst *argv, int magic, JSValueConst *data) {
	AjoHttpConnection *connection = JS_GetOpaque(data[0], ajo_http_ref_class); const char *text; size_t length, unsent; uint8_t *write;
	(void)this_value; (void)magic; if (!connection || connection->writer_closed) return JS_FALSE;
	if (argc != 1 || !JS_IsString(argv[0])) return JS_ThrowTypeError(ctx, "SSE send requires a string");
	text = JS_ToCStringLen(ctx, &length, argv[0]); if (!text) return JS_EXCEPTION; unsent = connection->write_length - connection->write_offset;
	if (length > AJO_HTTP_SSE_CAP - unsent) { JS_FreeCString(ctx, text); ajo_connection_close(connection); return JS_FALSE; }
	if (connection->write_offset) memmove(connection->write, connection->write + connection->write_offset, unsent);
	write = realloc(connection->write, unsent + length); if (!write && length) { JS_FreeCString(ctx, text); ajo_connection_close(connection); return JS_FALSE; }
	connection->write = write; if (length) memcpy(write + unsent, text, length); connection->write_offset = 0; connection->write_length = unsent + length;
	JS_FreeCString(ctx, text); if (ajo_connection_drive(connection) < 0) { ajo_connection_close(connection); return JS_FALSE; } return JS_TRUE; }
static JSValue ajo_sse_close(JSContext *ctx, JSValueConst this_value, int argc,
	JSValueConst *argv, int magic, JSValueConst *data) {
	AjoHttpConnection *connection = JS_GetOpaque(data[0], ajo_http_ref_class);
	(void)ctx; (void)this_value; (void)argc; (void)argv; (void)magic; if (!connection || connection->writer_closed) return JS_UNDEFINED;
	connection->writer_closed = connection->close_after = 1; if (connection->write_offset == connection->write_length || ajo_connection_drive(connection) < 0) ajo_connection_close(connection); return JS_UNDEFINED; }
static int ajo_sse_prepare(AjoHttpConnection *connection, JSValueConst open) { /* Borrows open. */
	JSContext *ctx = connection->server->ctx; JSValue functions[2] = {JS_UNDEFINED, JS_UNDEFINED}, promise, send = JS_UNDEFINED, close = JS_UNDEFINED;
	JSValue writer = JS_NewObject(ctx); if (JS_IsException(writer)) return -1;
	promise = JS_NewPromiseCapability(ctx, functions); if (JS_IsException(promise)) { JS_FreeValue(ctx, functions[0]); JS_FreeValue(ctx, functions[1]); JS_FreeValue(ctx, writer); return -1; }
	send = JS_NewCFunctionData2(ctx, ajo_sse_send, "send", 1, 0, 1, (JSValueConst *)&connection->ref);
	close = JS_NewCFunctionData2(ctx, ajo_sse_close, "close", 0, 0, 1, (JSValueConst *)&connection->ref);
	if (JS_IsException(send) || JS_IsException(close) || ajo_put(ctx, writer, "send", &send) < 0 || ajo_put(ctx, writer, "close", &close) < 0 || ajo_put(ctx, writer, "closed", &promise) < 0) {
		JS_FreeValue(ctx, send); JS_FreeValue(ctx, close); JS_FreeValue(ctx, promise); JS_FreeValue(ctx, functions[0]); JS_FreeValue(ctx, functions[1]); JS_FreeValue(ctx, writer); return -1;
	}
	connection->stream_open = JS_DupValue(ctx, open); connection->stream_writer = writer; connection->stream_resolve = functions[0]; JS_FreeValue(ctx, functions[1]); return 0; }
static void ajo_sse_open(AjoHttpConnection *connection) {
	JSContext *ctx = connection->server->ctx; JSValue ref = JS_DupValue(ctx, connection->ref), open = connection->stream_open, writer = connection->stream_writer, result;
	connection->stream_open = connection->stream_writer = JS_UNDEFINED;
	result = JS_Call(ctx, open, JS_UNDEFINED, 1, (JSValueConst *)&writer); JS_FreeValue(ctx, open); JS_FreeValue(ctx, writer);
	connection = JS_GetOpaque(ref, ajo_http_ref_class);
	if (JS_IsException(result)) { ajo_loop_dump_exception(ctx); if (connection) ajo_connection_close(connection); }
	else { JS_FreeValue(ctx, result); } JS_FreeValue(ctx, ref); }
static int ajo_header_line(AjoHttpConnection *connection, AjoBuffer *output,
	const char *name, JSValueConst value, int emit, int is_connection) {
	JSContext *ctx = connection->server->ctx; int64_t length = 1, index;
	if (JS_IsArray(value) && JS_GetLength(ctx, value, &length) < 0) return -1;
	for (index = 0; index < length; index++) {
		JSValue item = JS_IsArray(value) ? JS_GetPropertyInt64(ctx, value, index) : JS_DupValue(ctx, value);
		const char *text; size_t size, at; int failed = 0;
		if (JS_IsException(item)) return -1;
		if (!JS_IsString(item)) { JS_FreeValue(ctx, item); JS_ThrowTypeError(ctx, "response header values must be strings"); return -1; }
		text = JS_ToCStringLen(ctx, &size, item);
		if (!text) { JS_FreeValue(ctx, item); return -1; }
		for (at = 0; at < size; at++) if (((unsigned char)text[at] < 32 && text[at] != '\t') || text[at] == 127) failed = 1;
		if (!failed && is_connection && ajo_has_token(text, "close")) connection->close_after = 1;
		if (!failed && emit && (ajo_buffer_text(output, name) < 0 || ajo_buffer_text(output, ": ") < 0 ||
			ajo_buffer_add(output, text, size) < 0 || ajo_buffer_text(output, "\r\n") < 0)) failed = 1;
		JS_FreeCString(ctx, text); JS_FreeValue(ctx, item);
		if (failed) { JS_ThrowTypeError(ctx, "invalid response header"); return -1; }
	}
	return 0; }
static int ajo_response(AjoHttpConnection *connection, JSValueConst response) { /* Borrows response. */
	JSContext *ctx = connection->server->ctx; JSPropertyEnum *properties = NULL; uint32_t count = 0, index;
	JSValue status_value = JS_UNDEFINED, headers = JS_UNDEFINED, body = JS_UNDEFINED, sse = JS_UNDEFINED; AjoBuffer output = {0};
	AjoFileBody *file_body = NULL; const char *body_text = NULL; const uint8_t *body_bytes = NULL; size_t body_length = 0; double status_number; int32_t status = 200;
	char line[128]; int size, suppress, stream;
	if (!JS_IsObject(response)) return JS_ThrowTypeError(ctx, "handler response must be an object"), -1;
	status_value = JS_GetPropertyStr(ctx, response, "status"); headers = JS_GetPropertyStr(ctx, response, "headers");
	body = JS_GetPropertyStr(ctx, response, "body"); sse = JS_GetPropertyStr(ctx, response, "sse");
	if (JS_IsException(status_value) || JS_IsException(headers) || JS_IsException(body) || JS_IsException(sse)) goto failed;
	file_body = ajo_file_body_get(body);
	stream = !JS_IsUndefined(sse); if (stream && !JS_IsUndefined(body)) { JS_ThrowTypeError(ctx, "response body and sse are mutually exclusive"); goto failed; }
	if (stream && !JS_IsFunction(ctx, sse)) { JS_ThrowTypeError(ctx, "response sse must be a function"); goto failed; }
	if (!JS_IsUndefined(status_value) && (!JS_IsNumber(status_value) || JS_ToFloat64(ctx, &status_number, status_value) < 0 ||
		!isfinite(status_number) || status_number < 200 || status_number > 599 || floor(status_number) != status_number || JS_ToInt32(ctx, &status, status_value) < 0))
		{ JS_ThrowRangeError(ctx, "response status must be an integer from 200 to 599"); goto failed; }
	if (JS_IsUndefined(body)) body_length = 0;
	else if (file_body) { if (file_body->fd < 0) { JS_ThrowInternalError(ctx, "response file body is no longer available"); goto failed; } body_length = file_body->remaining; }
	else if (JS_IsString(body)) { body_text = JS_ToCStringLen(ctx, &body_length, body); if (!body_text) { goto failed; } body_bytes = (const uint8_t *)body_text; }
	else if (JS_GetTypedArrayType(body) != JS_TYPED_ARRAY_UINT8) { JS_ThrowTypeError(ctx, "response body must be a string or Uint8Array"); goto failed; }
	size = snprintf(line, sizeof(line), "HTTP/1.1 %d %s\r\n", status, ajo_reason(status));
	if (size < 0 || (size_t)size >= sizeof(line) || ajo_buffer_add(&output, line, (size_t)size) < 0) goto memory;
	if (stream) connection->close_after = 1;
	if (!JS_IsUndefined(headers)) {
		if (!JS_IsObject(headers)) { JS_ThrowTypeError(ctx, "response headers must be an object"); goto failed; }
		if (JS_GetOwnPropertyNames(ctx, &properties, &count, headers, JS_GPN_STRING_MASK | JS_GPN_ENUM_ONLY) < 0) goto failed;
		for (index = 0; index < count; index++) {
			const char *name = JS_AtomToCString(ctx, properties[index].atom); JSValue value;
			int reserved, is_connection;
			if (!name) goto failed;
			value = JS_GetProperty(ctx, headers, properties[index].atom);
			is_connection = !strcasecmp(name, "connection"); reserved = !strcasecmp(name, "content-length") || !strcasecmp(name, "transfer-encoding") || is_connection || (stream &&
				(!strcasecmp(name, "content-type") || !strcasecmp(name, "cache-control") || !strcasecmp(name, "x-accel-buffering")));
			if (!ajo_token(name) || JS_IsException(value) || ajo_header_line(connection, &output, name, value,
				!reserved, is_connection) < 0) { JS_FreeValue(ctx, value); JS_FreeCString(ctx, name); goto failed; }
			JS_FreeValue(ctx, value); JS_FreeCString(ctx, name);
		}
	}
	/* Header getters can detach or resize a byte body. Borrow its storage only
	   after the last JavaScript call and copy it before JavaScript can run again. */
	if (JS_GetTypedArrayType(body) == JS_TYPED_ARRAY_UINT8) {
		body_bytes = JS_GetUint8Array(ctx, &body_length, body);
		if (JS_HasException(ctx)) goto failed;
	}
	if (connection->close_after && ajo_buffer_text(&output, "Connection: close\r\n") < 0) goto memory;
	if (stream && ajo_buffer_text(&output, "Content-Type: text/event-stream\r\nCache-Control: no-store\r\nX-Accel-Buffering: no\r\n") < 0) goto memory;
	suppress = status == 204 || status == 304;
	if (!suppress && !stream) {
		size = snprintf(line, sizeof(line), "Content-Length: %zu\r\n", body_length);
		if (size < 0 || (size_t)size >= sizeof(line) || ajo_buffer_add(&output, line, (size_t)size) < 0) goto memory;
	}
	if (ajo_buffer_text(&output, "\r\n") < 0 || (!file_body && !suppress && !connection->head_method &&
		body_length && ajo_buffer_add(&output, body_bytes, body_length) < 0)) goto memory;
	if (stream && ajo_sse_prepare(connection, sse) < 0) goto failed;
	if (file_body) {
		if (suppress || connection->head_method) { ajo_file_body_discard(file_body); }
		else {
			/* The response opaque owns fd through validation; the connection owns it after this handoff. */
			connection->file_fd = file_body->fd; connection->file_offset = file_body->offset;
			connection->file_remaining = file_body->remaining; file_body->fd = -1;
		}
	}
	free(connection->write); connection->write = output.data; connection->write_length = output.length;
	connection->write_offset = 0; connection->streaming = stream; JS_FreePropertyEnum(ctx, properties, count);
	JS_FreeCString(ctx, body_text); JS_FreeValue(ctx, status_value); JS_FreeValue(ctx, headers); JS_FreeValue(ctx, body); JS_FreeValue(ctx, sse); return 0;
memory:
	JS_ThrowOutOfMemory(ctx);
failed:
	if (file_body) { ajo_file_body_discard(file_body); } free(output.data); JS_FreePropertyEnum(ctx, properties, count); JS_FreeCString(ctx, body_text);
	JS_FreeValue(ctx, status_value); JS_FreeValue(ctx, headers); JS_FreeValue(ctx, body); JS_FreeValue(ctx, sse); return -1; }
static void ajo_handler_values_free(AjoHttpConnection *connection) {
	JSContext *ctx = connection->server->ctx;
	JS_FreeValue(ctx, connection->request); JS_FreeValue(ctx, connection->pending);
	JS_FreeValue(ctx, connection->settled[0]); JS_FreeValue(ctx, connection->settled[1]);
	connection->request = connection->pending = connection->settled[0] = connection->settled[1] = JS_UNDEFINED; }
static int ajo_handler_done(AjoHttpConnection *connection, JSValueConst value, int rejected) { /* Borrows value. */
	JSContext *ctx = connection->server->ctx;
	if (rejected) { JS_Throw(ctx, JS_DupValue(ctx, value)); ajo_loop_dump_exception(ctx); }
	if (rejected || ajo_response(connection, value) < 0) {
		if (!rejected) ajo_loop_dump_exception(ctx);
		if (ajo_hard_error(connection, 500) < 0) { ajo_handler_values_free(connection); return -1; }
	}
	ajo_handler_values_free(connection); connection->response_ready = 1;
	if (connection->streaming) connection->state = AJO_STREAM;
	else if (connection->body_done) connection->state = AJO_WRITE;
	else if (connection->body_called) connection->state = AJO_READ_BODY;
	else if (connection->body_kind == AJO_BODY_LENGTH && connection->body_expected > AJO_HTTP_DRAIN_CAP)
		{ connection->close_after = 1; connection->state = AJO_WRITE; }
	else connection->state = AJO_READ_BODY;
	return ajo_connection_drive(connection); }
static JSValue ajo_handler_settled(JSContext *ctx, JSValueConst this_value, int argc,
	JSValueConst *argv, int magic, JSValueConst *data) {
	AjoHttpConnection *connection = JS_GetOpaque(data[0], ajo_http_ref_class);
	(void)ctx; (void)this_value;
	if (connection && ajo_handler_done(connection, argc ? argv[0] : JS_UNDEFINED, magic) < 0) { ajo_connection_close(connection); }
	return JS_UNDEFINED; }
static JSValue ajo_headers_object(JSContext *ctx, AjoHeader *headers, size_t count) {
	JSValue object = JS_NewObject(ctx); size_t index, scan;
	if (JS_IsException(object)) return object;
	for (index = 0; index < count; index++) {
		JSValue value; uint32_t repeated = 0, at = 0;
		for (scan = 0; scan < index; scan++) if (!strcmp(headers[index].name, headers[scan].name)) { repeated = 1; break; }
		if (repeated) continue;
		for (scan = index; scan < count; scan++) if (!strcmp(headers[index].name, headers[scan].name)) at++;
		if (at == 1) value = JS_NewString(ctx, headers[index].value);
		else {
			value = JS_NewArray(ctx); at = 0;
			for (scan = index; scan < count; scan++) if (!strcmp(headers[index].name, headers[scan].name) &&
				JS_SetPropertyUint32(ctx, value, at++, JS_NewString(ctx, headers[scan].value)) < 0) break;
			if (scan < count) { JS_FreeValue(ctx, value); value = JS_EXCEPTION; }
		}
		if (JS_IsException(value) || ajo_set(ctx, object, headers[index].name, value) < 0) { JS_FreeValue(ctx, object); return JS_EXCEPTION; }
	}
	return object; }
static int ajo_decimal(const char *text, size_t *number) {
	size_t value = 0; if (!*text) return -1;
	for (; *text; text++) { unsigned digit = (unsigned)(*text - '0'); if (digit > 9 || value > (SIZE_MAX - digit) / 10) return -1; value = value * 10 + digit; }
	*number = value; return 0; }
static int ajo_dispatch(AjoHttpConnection *connection) {
	JSContext *ctx = connection->server->ctx; JSValue result, then;
	result = JS_Call(ctx, connection->server->handler, JS_UNDEFINED, 1, (JSValueConst *)&connection->request); /* Owns result. */
	if (JS_IsException(result)) { JSValue reason = JS_GetException(ctx); int status = ajo_handler_done(connection, reason, 1); JS_FreeValue(ctx, reason); return status; }
	if (!JS_IsPromise(result)) { int status = ajo_handler_done(connection, result, 0); JS_FreeValue(ctx, result); return status; }
	connection->pending = result; /* Transfers result to the connection. */
	connection->settled[0] = JS_NewCFunctionData2(ctx, ajo_handler_settled, "httpFulfilled", 1, 0, 1, (JSValueConst *)&connection->ref);
	connection->settled[1] = JS_NewCFunctionData2(ctx, ajo_handler_settled, "httpRejected", 1, 1, 1, (JSValueConst *)&connection->ref);
	if (JS_IsException(connection->settled[0]) || JS_IsException(connection->settled[1])) goto failed;
	then = JS_PromiseThen(ctx, result, connection->settled[0], connection->settled[1]);
	if (JS_IsException(then)) { goto failed; } JS_FreeValue(ctx, then); return 0;
failed:
	ajo_loop_dump_exception(ctx); if (ajo_hard_error(connection, 500) < 0) return -1;
	ajo_handler_values_free(connection); return 0; }
static int ajo_parse_head(AjoHttpConnection *connection) {
	JSContext *ctx = connection->server->ctx; AjoHeader *headers = NULL; size_t count = 0, marker, body_at;
	char *request_end, *cursor, *next, *method, *target, *version, *space, *query; JSValue header_object = JS_UNDEFINED, body_function = JS_UNDEFINED, target_value = JS_UNDEFINED;
	int content_length = 0, transfer = 0, host = 0;
	for (marker = 0; marker + 3 < connection->head_length; marker++) if (!memcmp(connection->head + marker, "\r\n\r\n", 4)) break;
	if (marker + 3 >= connection->head_length) { if (connection->head_length == AJO_HTTP_HEAD_CAP) return ajo_hard_error(connection, 431); return 0; }
	body_at = marker + 4; connection->head[connection->head_length] = 0; request_end = strstr(connection->head, "\r\n");
	if (!request_end || request_end > connection->head + marker) { goto malformed; } *request_end = 0; method = connection->head;
	space = strchr(method, ' '); if (!space) { goto malformed; } *space++ = 0; target = space; space = strchr(target, ' ');
	if (!space) { goto malformed; } *space++ = 0; version = space;
	if (!ajo_token(method) || !*target || strcmp(version, "HTTP/1.1") || strchr(version, ' ')) goto malformed;
	for (cursor = target; *cursor; cursor++) if ((unsigned char)*cursor < 32 || *cursor == 127) goto malformed;
	for (cursor = request_end + 2; cursor < connection->head + marker; cursor = next + 2) {
		char *colon; next = strstr(cursor, "\r\n"); if (!next || next > connection->head + marker) { goto malformed; } *next = 0;
		colon = strchr(cursor, ':'); if (!colon || colon == cursor) { goto malformed; } *colon++ = 0;
		for (space = cursor; *space; space++) { if (*space >= 'A' && *space <= 'Z') *space += 'a' - 'A'; if (!ajo_token_char((unsigned char)*space)) goto malformed; }
		while (*colon == ' ' || *colon == '\t') { colon++; } space = colon + strlen(colon); while (space > colon && (space[-1] == ' ' || space[-1] == '\t')) { *--space = 0; }
		for (space = colon; *space; space++) if (((unsigned char)*space < 32 && *space != '\t') || *space == 127) goto malformed;
		if (count == AJO_HTTP_HEADER_CAP) { free(headers); return ajo_hard_error(connection, 431); }
		{ AjoHeader *grown = realloc(headers, (count + 1) * sizeof(*headers)); if (!grown) { goto memory; } headers = grown; headers[count++] = (AjoHeader){cursor, colon}; }
		if (!strcmp(cursor, "content-length")) { if (content_length++ || ajo_decimal(colon, &connection->body_expected) < 0) goto malformed; }
		else if (!strcmp(cursor, "transfer-encoding")) { if (transfer++ || strcasecmp(colon, "chunked")) goto malformed; }
		else if (!strcmp(cursor, "host")) host++;
		else if (!strcmp(cursor, "connection") && ajo_has_token(colon, "close")) connection->close_after = 1;
	}
	/* HTTP/1.1 requires exactly one Host; zero or duplicates are a smuggling vector. */
	if (host != 1) goto malformed;
	if (content_length && transfer) goto malformed;
	connection->body_kind = transfer ? AJO_BODY_CHUNKED : content_length ? AJO_BODY_LENGTH : AJO_BODY_NONE;
	connection->chunk_state = AJO_CHUNK_SIZE; connection->body_done = connection->body_kind == AJO_BODY_NONE ||
		(connection->body_kind == AJO_BODY_LENGTH && !connection->body_expected); connection->head_method = !strcmp(method, "HEAD");
	connection->request = JS_NewObject(ctx); header_object = ajo_headers_object(ctx, headers, count); target_value = JS_NewString(ctx, target); query = strchr(target, '?');
	if (query) *query++ = 0;
	body_function = JS_NewCFunctionData2(ctx, ajo_request_body, "body", 1, 0, 1, (JSValueConst *)&connection->ref);
	if (JS_IsException(connection->request) || JS_IsException(header_object) || JS_IsException(target_value) || JS_IsException(body_function) ||
		ajo_set(ctx, connection->request, "method", JS_NewString(ctx, method)) < 0 ||
		ajo_put(ctx, connection->request, "target", &target_value) < 0 ||
		ajo_set(ctx, connection->request, "path", JS_NewString(ctx, target)) < 0 || ajo_set(ctx, connection->request, "query", JS_NewString(ctx, query ? query : "")) < 0 ||
		ajo_put(ctx, connection->request, "headers", &header_object) < 0 || ajo_set(ctx, connection->request, "remoteAddress", JS_NewString(ctx, connection->remote)) < 0 ||
		ajo_put(ctx, connection->request, "body", &body_function) < 0) goto exception;
	header_object = target_value = body_function = JS_UNDEFINED; free(headers); ajo_consume(connection, body_at); connection->state = AJO_HANDLER;
	return ajo_dispatch(connection);
memory:
	JS_ThrowOutOfMemory(ctx);
exception:
	ajo_loop_dump_exception(ctx); JS_FreeValue(ctx, header_object); JS_FreeValue(ctx, target_value); JS_FreeValue(ctx, body_function); free(headers); return ajo_hard_error(connection, 500);
malformed:
	free(headers); return ajo_hard_error(connection, 400); }
static void ajo_next_request(AjoHttpConnection *connection) {
	ajo_connection_file_close(connection); free(connection->write); connection->write = NULL; ajo_request_free(connection);
	connection->request_at = ajo_loop_now();
	connection->state = AJO_READ_HEAD; connection->body_kind = AJO_BODY_NONE; connection->close_after = connection->head_method = 0;
	connection->response_ready = connection->body_called = connection->body_done = connection->streaming = connection->writer_closed = 0;
	connection->body_expected = connection->body_seen = connection->chunk_left = connection->body_limit = connection->write_length = connection->write_offset = 0; }
static int ajo_connection_drive(AjoHttpConnection *connection) {
	if (connection->state == AJO_READ_HEAD && ajo_parse_head(connection) < 0) return -1;
	if (connection->state == AJO_READ_BODY && ajo_body_drive(connection) < 0) return -1;
	return ajo_watch(connection, connection->state == AJO_WRITE ? EPOLLOUT | EPOLLRDHUP :
		connection->state == AJO_STREAM ? EPOLLIN | EPOLLRDHUP | (connection->write_offset < connection->write_length ? EPOLLOUT : 0) :
		(connection->state == AJO_READ_HEAD || connection->state == AJO_READ_BODY) ? EPOLLIN | EPOLLRDHUP : 0); }
static void ajo_connection_ready(AjoLoop *loop, int fd, int events, void *opaque) {
	AjoHttpConnection *connection = opaque; ssize_t count; int64_t now = ajo_loop_now(); (void)loop; (void)fd;
	if (now >= 0) connection->active_at = now;
	if (connection->state == AJO_STREAM) {
		char discard[256];
		if (events & (EPOLLRDHUP | EPOLLHUP | EPOLLERR)) { ajo_connection_close(connection); return; }
		if (events & EPOLLIN) for (;;) { count = recv(connection->fd, discard, sizeof(discard), 0); if (count > 0) continue; if (!count) { ajo_connection_close(connection); return; } if (errno == EINTR) continue; if (errno != EAGAIN && errno != EWOULDBLOCK) { ajo_connection_close(connection); return; } break; }
		while (connection->write_offset < connection->write_length) { count = send(connection->fd, connection->write + connection->write_offset,
			connection->write_length - connection->write_offset, MSG_NOSIGNAL); if (count > 0) connection->write_offset += (size_t)count;
			else if (count < 0 && errno == EINTR) continue; else if (count < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) return; else { ajo_connection_close(connection); return; } }
		free(connection->write); connection->write = NULL; connection->write_length = connection->write_offset = 0;
		if (!JS_IsUndefined(connection->stream_open)) { ajo_sse_open(connection); return; }
		if (connection->writer_closed) { ajo_connection_close(connection); return; }
		if (ajo_connection_drive(connection) < 0) { ajo_connection_close(connection); } return;
	}
	if (connection->state == AJO_WRITE) {
		/* When a sendfile body follows, MSG_MORE holds the header so it rides
		   the same segment as the first file bytes; the sendfile that always
		   follows uncorks it, so nothing can linger. */
		int flags = MSG_NOSIGNAL | (connection->file_fd >= 0 && connection->file_remaining ? MSG_MORE : 0);
		while (connection->write_offset < connection->write_length) { count = send(connection->fd, connection->write + connection->write_offset,
			connection->write_length - connection->write_offset, flags); if (count > 0) connection->write_offset += (size_t)count;
			else if (count < 0 && errno == EINTR) continue; else if (count < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) return; else { ajo_connection_close(connection); return; } }
		if (connection->file_fd >= 0) { int result = ajo_connection_file_write(connection);
			if (result < 0) { ajo_connection_close(connection); return; } if (!result) { return; } ajo_connection_file_close(connection); }
		if (connection->close_after || connection->server->closing) { ajo_connection_close(connection); return; }
		ajo_next_request(connection); if (ajo_connection_drive(connection) < 0) { ajo_connection_close(connection); } return;
	}
	if (!(events & (EPOLLIN | EPOLLRDHUP | EPOLLHUP | EPOLLERR))) return;
	for (;;) {
		if (ajo_connection_drive(connection) < 0) { ajo_connection_close(connection); return; }
		if (connection->state != AJO_READ_HEAD && connection->state != AJO_READ_BODY) return;
		if (connection->head_length == AJO_HTTP_HEAD_CAP) { if (ajo_hard_error(connection, connection->state == AJO_READ_HEAD ? 431 : 400) < 0) ajo_connection_close(connection); else if (ajo_connection_drive(connection) < 0) ajo_connection_close(connection); return; }
		count = recv(connection->fd, connection->head + connection->head_length, AJO_HTTP_HEAD_CAP - connection->head_length, 0);
		if (count > 0) {
			/* The first byte after an idle stretch opens a fresh request budget. */
			if (connection->state == AJO_READ_HEAD && !connection->head_length && now >= 0) connection->request_at = now;
			connection->head_length += (size_t)count; continue; }
		if (count < 0 && errno == EINTR) { continue; } if (count < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) return;
		if (!count && connection->state == AJO_READ_HEAD && !connection->head_length) { ajo_connection_close(connection); return; }
		if (connection->state == AJO_READ_BODY && connection->body_called) ajo_body_reject(connection, 400);
		else if (ajo_hard_error(connection, 400) < 0) { ajo_connection_close(connection); return; }
		if (ajo_connection_drive(connection) < 0) { ajo_connection_close(connection); } return;
	} }
/* One periodic sweep enforces both connection budgets: a peer idle between
   requests is closed at idle_ms, a trickled header is refused with 408 at
   idle_ms, and a request that cannot finish -- body, handler or write -- is
   cut at request_ms. SSE streams are exempt: long-lived by design, bounded
   by their own write cap. */
static JSValue ajo_server_sweep(JSContext *ctx, JSValueConst this_value,
	int argc, JSValueConst *argv, int magic, JSValueConst *data) {
	AjoHttpServer *server = JS_GetOpaque(data[0], ajo_http_ref_class);
	AjoHttpConnection *connection, *next; int64_t now;
	(void)ctx; (void)this_value; (void)argc; (void)argv; (void)magic;
	if (!server) return JS_UNDEFINED;
	now = ajo_loop_now(); if (now < 0) return JS_UNDEFINED;
	for (connection = server->connections; connection; connection = next) {
		next = connection->next;
		if (connection->state == AJO_STREAM) continue;
		if (connection->state == AJO_READ_HEAD && !connection->head_length) {
			if (now - connection->active_at >= server->idle_ms) ajo_connection_close(connection);
		} else if (connection->state == AJO_READ_HEAD) {
			if (now - connection->request_at >= server->idle_ms &&
				(ajo_hard_error(connection, 408) < 0 || ajo_connection_drive(connection) < 0))
				ajo_connection_close(connection);
		} else if (now - connection->request_at >= server->request_ms) {
			if (connection->state == AJO_READ_BODY && connection->body_called) {
				ajo_body_reject(connection, 408);
				if (ajo_connection_drive(connection) < 0) ajo_connection_close(connection);
			} else if (connection->state == AJO_READ_BODY) {
				if (ajo_hard_error(connection, 408) < 0 || ajo_connection_drive(connection) < 0)
					ajo_connection_close(connection);
			} else ajo_connection_close(connection);
		}
	}
	return JS_UNDEFINED; }
static void ajo_accept_ready(AjoLoop *loop, int fd, int events, void *opaque) {
	AjoHttpServer *server = opaque; (void)loop; (void)events;
	for (;;) {
		struct sockaddr_storage address; socklen_t length = sizeof(address); AjoHttpConnection *connection;
		int client = accept4(fd, (struct sockaddr *)&address, &length, SOCK_NONBLOCK | SOCK_CLOEXEC);
		int nodelay = 1;
		if (client < 0) {
			if (errno == EINTR) { continue; }
			if ((errno == EMFILE || errno == ENFILE) && server->reserve_fd >= 0) {
				/* Out of descriptors: give the reserve back, drain one pending
				   connection so the backlog does not hold dead clients, and
				   re-take the reserve. Never spin; warn at most once per five
				   seconds so a sustained burst cannot flood the log. */
				int64_t now = ajo_loop_now();
				close(server->reserve_fd); server->reserve_fd = -1;
				client = accept4(fd, NULL, NULL, SOCK_NONBLOCK | SOCK_CLOEXEC);
				if (client >= 0) { close(client); }
				server->reserve_fd = open("/dev/null", O_RDONLY | O_CLOEXEC);
				if (now >= 0 && (!server->warned_at || now - server->warned_at >= 5000)) {
					fprintf(stderr, "[ajo] [warning] file descriptors exhausted; refusing connections\n");
					server->warned_at = now;
				}
				if (client >= 0) { continue; } return;
			}
			if (errno != EAGAIN && errno != EWOULDBLOCK) { fprintf(stderr, "[ajo] [error] accept failed: %s\n", strerror(errno)); }
			return; }
		/* Nagle would batch small writes; SSE frames must leave immediately. */
		setsockopt(client, IPPROTO_TCP, TCP_NODELAY, &nodelay, sizeof(nodelay));
		connection = calloc(1, sizeof(*connection));
		if (!connection) { close(client); continue; }
		connection->server = server; connection->fd = client; connection->file_fd = -1; connection->state = AJO_READ_HEAD;
		connection->active_at = connection->request_at = ajo_loop_now();
		connection->request = connection->pending = connection->settled[0] = connection->settled[1] = JS_UNDEFINED;
		connection->body_promise = connection->body_resolve = connection->body_reject = JS_UNDEFINED;
		connection->stream_open = connection->stream_writer = connection->stream_resolve = JS_UNDEFINED;
		if (getnameinfo((struct sockaddr *)&address, length, connection->remote, sizeof(connection->remote), NULL, 0, NI_NUMERICHOST)) strcpy(connection->remote, "unknown");
		connection->ref = JS_NewObjectClass(server->ctx, ajo_http_ref_class);
		if (JS_IsException(connection->ref) || JS_SetOpaque(connection->ref, connection) < 0) { if (JS_HasException(server->ctx)) { ajo_loop_dump_exception(server->ctx); } JS_FreeValue(server->ctx, connection->ref); close(client); free(connection); continue; }
		connection->next = server->connections; server->connections = connection;
		if (ajo_watch(connection, EPOLLIN | EPOLLRDHUP) < 0) ajo_connection_close(connection);
	} }
static void ajo_server_stop(void *opaque) {
	AjoHttpServer *server = opaque;
	AjoHttpConnection *connection, *next;
	if (server->closing) { return; } server->closing = 1;
	/* From here the shutdown drain owns termination; a live sweep timer would
	   only keep the loop awake for connections the drain already bounds. */
	ajo_server_sweep_stop(server);
	if (server->fd >= 0) { ajo_loop_del_fd(server->loop, server->fd); close(server->fd); server->fd = -1; }
	if (!server->connections) { ajo_server_free(server); return; }
	for (connection = server->connections; connection; connection = next) { next = connection->next; if (connection->state == AJO_READ_HEAD) ajo_connection_close(connection); } }
static JSValue ajo_server_close(JSContext *ctx, JSValueConst this_value, int argc,
	JSValueConst *argv, int magic, JSValueConst *data) {
	AjoHttpServer *server = JS_GetOpaque(data[0], ajo_http_ref_class);
	(void)ctx; (void)this_value; (void)argc; (void)argv; (void)magic;
	if (server) { ajo_server_stop(server); } return JS_UNDEFINED; }
static int ajo_http_env_ms(JSContext *ctx, const char *name, int64_t fallback, int64_t *output) {
	const char *value = getenv(name); char *end; long long milliseconds;
	if (!value) { *output = fallback; return 0; }
	errno = 0; milliseconds = strtoll(value, &end, 10);
	if (errno || *end || milliseconds < 1 || milliseconds > INT32_MAX) {
		JS_ThrowRangeError(ctx, "%s must be an integer millisecond count from 1 to 2147483647", name); return -1;
	}
	*output = milliseconds; return 0; }
static JSValue ajo_serve(JSContext *ctx, JSValueConst this_value, int argc, JSValueConst *argv) {
	AjoLoop *loop = JS_GetContextOpaque(ctx); JSValue port_value = JS_UNDEFINED, host_value = JS_UNDEFINED;
	JSValue object = JS_UNDEFINED, close_function = JS_UNDEFINED, sweep_callback = JS_UNDEFINED; const char *host = NULL; char service[6];
	struct addrinfo hints = {0}, *addresses = NULL, *address; AjoHttpServer *server = NULL; double port_number; int32_t port; int listener = -1, option = 1, saved;
	int64_t idle_ms, request_ms, sweep_ms;
	(void)this_value;
	if (!loop) return JS_ThrowInternalError(ctx, "event loop is not installed");
	if (argc != 2 || !JS_IsObject(argv[0]) || !JS_IsFunction(ctx, argv[1])) return JS_ThrowTypeError(ctx, "serve requires options and a handler");
	if (ajo_http_env_ms(ctx, "AJO_HTTP_IDLE_MS", AJO_HTTP_IDLE_MS, &idle_ms) < 0 ||
		ajo_http_env_ms(ctx, "AJO_HTTP_REQUEST_MS", AJO_HTTP_REQUEST_MS, &request_ms) < 0) return JS_EXCEPTION;
	port_value = JS_GetPropertyStr(ctx, argv[0], "port"); host_value = JS_GetPropertyStr(ctx, argv[0], "host");
	if (JS_IsException(port_value) || JS_IsException(host_value)) goto failed;
	if (!JS_IsNumber(port_value) || JS_ToFloat64(ctx, &port_number, port_value) < 0 || !isfinite(port_number) ||
		port_number < 1 || port_number > 65535 || floor(port_number) != port_number || JS_ToInt32(ctx, &port, port_value) < 0)
		{ JS_ThrowRangeError(ctx, "port must be an integer from 1 to 65535"); goto failed; }
	if (JS_IsUndefined(host_value)) host = "127.0.0.1"; else if (!JS_IsString(host_value) || !(host = JS_ToCString(ctx, host_value)))
		{ if (!JS_HasException(ctx)) JS_ThrowTypeError(ctx, "host must be a string"); goto failed; }
	snprintf(service, sizeof(service), "%d", port); hints.ai_family = AF_UNSPEC; hints.ai_socktype = SOCK_STREAM; hints.ai_flags = AI_NUMERICSERV;
	if (getaddrinfo(host, service, &hints, &addresses)) { JS_ThrowInternalError(ctx, "cannot resolve listen host"); goto failed; }
	for (address = addresses; address; address = address->ai_next) {
		listener = socket(address->ai_family, SOCK_STREAM | SOCK_NONBLOCK | SOCK_CLOEXEC, address->ai_protocol);
		if (listener >= 0 && !setsockopt(listener, SOL_SOCKET, SO_REUSEADDR, &option, sizeof(option)) &&
			!bind(listener, address->ai_addr, address->ai_addrlen) && !listen(listener, 256)) break;
		if (listener >= 0) { close(listener); } listener = -1;
	}
	if (listener < 0) { saved = errno; JS_ThrowInternalError(ctx, "cannot listen: %s", strerror(saved)); goto failed; }
	server = calloc(1, sizeof(*server)); if (!server) { JS_ThrowOutOfMemory(ctx); goto failed; }
	server->sweep = JS_UNDEFINED; server->idle_ms = idle_ms; server->request_ms = request_ms;
	server->reserve_fd = open("/dev/null", O_RDONLY | O_CLOEXEC);
	server->loop = loop; server->ctx = ctx; server->fd = listener; listener = -1; server->handler = JS_DupValue(ctx, argv[1]);
	server->ref = JS_NewObjectClass(ctx, ajo_http_ref_class); object = JS_NewObject(ctx);
	if (JS_IsException(server->ref) || JS_SetOpaque(server->ref, server) < 0 || JS_IsException(object)) goto failed;
	close_function = JS_NewCFunctionData2(ctx, ajo_server_close, "close", 0, 0, 1, (JSValueConst *)&server->ref);
	if (JS_IsException(close_function) || ajo_put(ctx, object, "close", &close_function) < 0) goto failed;
	sweep_callback = JS_NewCFunctionData2(ctx, ajo_server_sweep, "httpSweep", 0, 0, 1, (JSValueConst *)&server->ref);
	if (JS_IsException(sweep_callback)) goto failed;
	sweep_ms = (idle_ms < request_ms ? idle_ms : request_ms) / 4;
	if (sweep_ms < 25) { sweep_ms = 25; }
	if (sweep_ms > AJO_HTTP_SWEEP_MAX_MS) { sweep_ms = AJO_HTTP_SWEEP_MAX_MS; }
	server->sweep = ajo_loop_set_interval(ctx, sweep_callback, sweep_ms);
	JS_FreeValue(ctx, sweep_callback); sweep_callback = JS_UNDEFINED;
	if (JS_IsException(server->sweep)) { server->sweep = JS_UNDEFINED; goto failed; }
	if (ajo_loop_on_shutdown(loop, ajo_server_stop, server) < 0 ||
		ajo_loop_add_fd(loop, server->fd, EPOLLIN, ajo_accept_ready, server) < 0) { JS_ThrowInternalError(ctx, "cannot register server lifecycle"); goto failed; }
	JS_FreeCString(ctx, JS_IsUndefined(host_value) ? NULL : host); freeaddrinfo(addresses);
	JS_FreeValue(ctx, port_value); JS_FreeValue(ctx, host_value); return object;
failed:
	JS_FreeCString(ctx, JS_IsUndefined(host_value) ? NULL : host); if (addresses) { freeaddrinfo(addresses); } if (listener >= 0) { close(listener); }
	JS_FreeValue(ctx, close_function); JS_FreeValue(ctx, sweep_callback); JS_FreeValue(ctx, object); JS_FreeValue(ctx, port_value); JS_FreeValue(ctx, host_value);
	if (server) { ajo_loop_off_shutdown(loop, ajo_server_stop, server); if (server->fd >= 0) { ajo_loop_del_fd(loop, server->fd); close(server->fd); }
		if (server->reserve_fd >= 0) { close(server->reserve_fd); }
		ajo_server_sweep_stop(server);
		if (!JS_IsException(server->ref)) { JS_SetOpaque(server->ref, NULL); } JS_FreeValue(ctx, server->ref); JS_FreeValue(ctx, server->handler); free(server); }
	return JS_EXCEPTION; }
static int ajo_http_exports(JSContext *ctx, JSModuleDef *module) {
	return JS_SetModuleExport(ctx, module, AJO_HTTP_SERVE_EXPORT, JS_NewCFunction(ctx, ajo_serve, AJO_HTTP_SERVE_EXPORT, 2)) < 0 ||
		JS_SetModuleExport(ctx, module, AJO_HTTP_FILES_EXPORT, JS_NewCFunction(ctx, ajo_static_files, AJO_HTTP_FILES_EXPORT, 1)) < 0 ? -1 : 0; }
JSModuleDef *ajo_http_module_init(JSContext *ctx) {
	JSRuntime *runtime = JS_GetRuntime(ctx);
	if (ajo_file_body_register(runtime) < 0) { return NULL; }
	if (!ajo_http_ref_class) { JS_NewClassID(runtime, &ajo_http_ref_class); }
	if (!JS_IsRegisteredClass(runtime, ajo_http_ref_class) && JS_NewClass(runtime, ajo_http_ref_class, &ajo_http_ref_definition) < 0) { return NULL; }
	return JS_NewCModule(ctx, AJO_HTTP_MODULE, ajo_http_exports); }
