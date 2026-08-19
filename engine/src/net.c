#define _GNU_SOURCE 1
#include <arpa/inet.h>
#include <errno.h>
#include <math.h>
#include <netdb.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/epoll.h>
#include <sys/socket.h>
#include <unistd.h>
#include <mbedtls/net_sockets.h>
#include <mbedtls/ssl.h>
#include <mbedtls/x509_crt.h>
#include <psa/crypto.h>
#include "loop.h"
#include "pool.h"
#include "modules.h"
#define AJO_NET_BODY_DEFAULT (8 * 1024 * 1024)
#define AJO_NET_CONNECT_DEFAULT 10000
#define AJO_NET_DEADLINE_DEFAULT 300000
#define AJO_NET_HEAD_CAP (32 * 1024)
typedef enum { AJO_NET_DNS, AJO_NET_CONNECT, AJO_NET_TLS, AJO_NET_WRITE,
	AJO_NET_HEAD, AJO_NET_BODY } AjoNetState;
typedef enum { AJO_NET_LENGTH, AJO_NET_CHUNKED, AJO_NET_EOF } AjoNetBody;
typedef enum { AJO_NET_CHUNK_SIZE, AJO_NET_CHUNK_DATA, AJO_NET_CHUNK_CRLF,
	AJO_NET_CHUNK_TRAILER } AjoNetChunk;
typedef struct AjoNetRequest AjoNetRequest;
typedef struct { uint8_t *data; size_t length, capacity; } AjoNetBuffer;
typedef struct { AjoPool *pool; } AjoNetModule; /* Holder-owned state; borrows the shared pool. */
struct AjoNetRequest {
	AjoLoop *loop; JSContext *ctx; AjoPool *pool; AjoNetState state;
	AjoNetBody body_kind; AjoNetChunk chunk_state;
	int fd, watching, tls, tls_ready, dead, dns_pending, dns_code, status;
	int connect_timeout, overall_timeout, destination_blocked, destination_attempted;
	size_t max_body, expected, chunk_left, write_offset;
	char *host, service[6], *method, *reason;
	struct addrinfo *addresses, *address;
	uint8_t input[AJO_NET_HEAD_CAP + 1]; size_t input_length;
	AjoNetBuffer write, body;
	JSValue handle, resolve, reject, timer, deadline, headers;
	mbedtls_ssl_context ssl; mbedtls_ssl_config config;
}; /* Owns native fields and every JSValue. */
static JSClassID ajo_net_handle_class, ajo_net_module_class;
static mbedtls_x509_crt ajo_net_ca;
static int ajo_net_ca_state, ajo_net_psa_ready;
static void ajo_net_ready(AjoLoop *, int, int, void *);
static void ajo_net_connect_next(AjoNetRequest *request);
static int ajo_net_set(JSContext *ctx, JSValueConst object, const char *name, JSValue value) {
	return JS_DefinePropertyValueStr(ctx, object, name, value, JS_PROP_C_W_E); } /* Consumes value. */
static int ajo_net_put(JSContext *ctx, JSValueConst object, const char *name, JSValue *value) {
	int result = ajo_net_set(ctx, object, name, *value); *value = JS_UNDEFINED; return result; }
static int ajo_net_buffer_add(AjoNetBuffer *buffer, const void *data,
	size_t length) {
	size_t capacity; uint8_t *bytes;
	if (length > SIZE_MAX - buffer->length) { return -1; }
	if (buffer->length + length > buffer->capacity) {
		capacity = buffer->capacity ? buffer->capacity : 256;
		while (capacity < buffer->length + length) {
			if (capacity > SIZE_MAX / 2) { capacity = buffer->length + length; break; }
			capacity *= 2; }
		bytes = realloc(buffer->data, capacity);
		if (!bytes) { return -1; }
		buffer->data = bytes; buffer->capacity = capacity; }
	if (length) { memcpy(buffer->data + buffer->length, data, length); }
	buffer->length += length; return 0; }
static int ajo_net_buffer_text(AjoNetBuffer *buffer, const char *text) {
	return ajo_net_buffer_add(buffer, text, strlen(text)); }
static int ajo_net_token(const char *text) {
	const unsigned char *at = (const unsigned char *)text;
	if (!*at) { return 0; }
	for (; *at; at++) {
		if (*at <= 32 || *at >= 127 || strchr("()<>@,;:\\\"/[]?={}\t", *at)) { return 0; } }
	return 1; }
static int ajo_net_field(const char *text, int allow_tab) {
	const unsigned char *at = (const unsigned char *)text;
	for (; *at; at++) { if ((*at < 32 && (!allow_tab || *at != '\t')) || *at == 127) { return 0; } }
	return 1; }
static int ajo_net_ipv4_global(const struct in_addr *address) {
	uint32_t value;
	memcpy(&value, address, sizeof(value)); value = ntohl(value);
	return (value & 0xff000000U) != 0x00000000U &&
		(value & 0xff000000U) != 0x0a000000U &&
		(value & 0xffc00000U) != 0x64400000U &&
		(value & 0xff000000U) != 0x7f000000U &&
		(value & 0xffff0000U) != 0xa9fe0000U &&
		(value & 0xfff00000U) != 0xac100000U &&
		(value & 0xffffff00U) != 0xc0000000U &&
		(value & 0xffffff00U) != 0xc0000200U &&
		(value & 0xffffff00U) != 0xc0586300U &&
		(value & 0xffff0000U) != 0xc0a80000U &&
		(value & 0xfffe0000U) != 0xc6120000U &&
		(value & 0xffffff00U) != 0xc6336400U &&
		(value & 0xffffff00U) != 0xcb007100U &&
		(value & 0xf0000000U) != 0xe0000000U &&
		(value & 0xf0000000U) != 0xf0000000U;
}
static int ajo_net_address_global(const struct sockaddr *address) {
	if (address->sa_family == AF_INET) {
		return ajo_net_ipv4_global(&((const struct sockaddr_in *)address)->sin_addr);
	}
	if (address->sa_family == AF_INET6) {
		const struct in6_addr *value = &((const struct sockaddr_in6 *)address)->sin6_addr;
		if (IN6_IS_ADDR_V4MAPPED(value)) {
			struct in_addr mapped;
			memcpy(&mapped, value->s6_addr + 12, sizeof(mapped));
			return ajo_net_ipv4_global(&mapped);
		}
		if (IN6_IS_ADDR_UNSPECIFIED(value) || IN6_IS_ADDR_LOOPBACK(value) ||
			IN6_IS_ADDR_LINKLOCAL(value) || IN6_IS_ADDR_SITELOCAL(value) ||
			IN6_IS_ADDR_MULTICAST(value) || (value->s6_addr[0] & 0xfe) == 0xfc ||
			(value->s6_addr[0] & 0xe0) != 0x20) { return 0; }
		return 1;
	}
	return 0;
}
static int ajo_net_reserved_header(const char *name) {
	static const char *const reserved[] = {
		"Host", "Content-Length", "Transfer-Encoding", "Connection",
		"Proxy-Connection", "Keep-Alive", "Proxy-Authenticate",
		"Proxy-Authorization", "TE", "Trailer", "Upgrade", "Expect",
		"Accept-Encoding",
	};
	size_t index;
	for (index = 0; index < sizeof(reserved) / sizeof(*reserved); index++) {
		if (!strcasecmp(name, reserved[index])) { return 1; }
	}
	return 0;
}
static int ajo_net_text(JSContext *ctx, JSValueConst value, const char *name,
	char **output) {
	const char *text; size_t length;
	if (!JS_IsString(value)) { JS_ThrowTypeError(ctx, "%s must be a string", name); return -1; }
	text = JS_ToCStringLen(ctx, &length, value);
	if (!text) { return -1; }
	*output = malloc(length + 1);
	if (!*output) { JS_FreeCString(ctx, text); JS_ThrowOutOfMemory(ctx); return -1; }
	memcpy(*output, text, length + 1); JS_FreeCString(ctx, text);
	if (memchr(*output, '\0', length)) {
		free(*output); *output = NULL;
		JS_ThrowTypeError(ctx, "%s must not contain NUL", name); return -1; }
	return 0; }
static int ajo_net_number(JSContext *ctx, JSValueConst options, const char *name,
	double fallback, double maximum, double *output) {
	JSValue value = JS_GetPropertyStr(ctx, options, name); double number;
	if (JS_IsException(value)) { return -1; }
	if (JS_IsUndefined(value)) { number = fallback; }
	else if (!JS_IsNumber(value) || JS_ToFloat64(ctx, &number, value) < 0 ||
		!isfinite(number) || number < 0 || number > maximum || floor(number) != number) {
		JS_FreeValue(ctx, value);
		JS_ThrowTypeError(ctx, "%s must be a non-negative integer", name); return -1; }
	JS_FreeValue(ctx, value); *output = number; return 0; }
static void ajo_net_timer_stop(AjoNetRequest *request, JSValue *slot) {
	JSValue global, clear, result;
	if (JS_IsUndefined(*slot)) { return; }
	global = JS_GetGlobalObject(request->ctx);
	clear = JS_IsException(global) ? JS_EXCEPTION :
		JS_GetPropertyStr(request->ctx, global, "clearTimeout");
	if (!JS_IsException(clear)) {
		result = JS_Call(request->ctx, clear, global, 1, (JSValueConst *)slot);
		if (JS_IsException(result)) { ajo_loop_dump_exception(request->ctx); }
		else { JS_FreeValue(request->ctx, result); } }
	JS_FreeValue(request->ctx, clear); JS_FreeValue(request->ctx, global);
	JS_FreeValue(request->ctx, *slot); *slot = JS_UNDEFINED; }
static void ajo_net_timer_clear(AjoNetRequest *request) { ajo_net_timer_stop(request, &request->timer); }
static void ajo_net_close(AjoNetRequest *request) {
	ajo_net_timer_clear(request);
	ajo_net_timer_stop(request, &request->deadline);
	if (request->watching) {
		ajo_loop_del_fd(request->loop, request->fd); request->watching = 0; }
	if (request->fd >= 0) { close(request->fd); request->fd = -1; }
	if (request->tls_ready) {
		mbedtls_ssl_free(&request->ssl); mbedtls_ssl_config_free(&request->config);
		request->tls_ready = 0; } }
static int ajo_net_watch(AjoNetRequest *request, int events) {
	if (request->watching) {
		if (ajo_loop_del_fd(request->loop, request->fd) < 0) { return -1; }
		request->watching = 0; }
	if (events && ajo_loop_add_fd(request->loop, request->fd, events,
		ajo_net_ready, request) < 0) { return -1; }
	request->watching = !!events; return 0; }
static void ajo_net_native_free(AjoNetRequest *request) {
	if (request->addresses) { freeaddrinfo(request->addresses); }
	free(request->host); free(request->method); free(request->reason);
	free(request->write.data); free(request->body.data); free(request); }
static JSValue ajo_net_error(JSContext *ctx, const char *code,
	const char *message, int aborting) {
	JSValue error = aborting ? JS_NewError(ctx) : JS_NewTypeError(ctx, "%s", message);
	if (JS_IsException(error)) { return error; }
	if (aborting && (ajo_net_set(ctx, error, "name",
		JS_NewString(ctx, "AbortError")) < 0 || ajo_net_set(ctx, error, "message",
		JS_NewString(ctx, message)) < 0)) { JS_FreeValue(ctx, error); return JS_EXCEPTION; }
	if (code && ajo_net_set(ctx, error, "code", JS_NewString(ctx, code)) < 0) {
		JS_FreeValue(ctx, error); return JS_EXCEPTION; }
	return error; }
static void ajo_net_settle(AjoNetRequest *request, JSValue value, int rejected) {
	JSContext *ctx = request->ctx; JSValue result;
	ajo_net_close(request); JS_SetOpaque(request->handle, NULL);
	result = JS_Call(ctx, rejected ? request->reject : request->resolve,
		JS_UNDEFINED, 1, (JSValueConst *)&value);
	if (JS_IsException(result)) { ajo_loop_dump_exception(ctx); }
	else { JS_FreeValue(ctx, result); }
	JS_FreeValue(ctx, value); JS_FreeValue(ctx, request->resolve);
	JS_FreeValue(ctx, request->reject); JS_FreeValue(ctx, request->headers);
	JS_FreeValue(ctx, request->handle);
	request->resolve = request->reject = request->headers = request->handle = JS_UNDEFINED;
	if (request->dns_pending) { request->dead = 1; }
	else { ajo_net_native_free(request); } }
static void ajo_net_fail(AjoNetRequest *request, const char *code,
	const char *message) {
	JSValue error = ajo_net_error(request->ctx, code, message, 0);
	if (JS_IsException(error)) { error = JS_GetException(request->ctx); }
	ajo_net_settle(request, error, 1); }
static void ajo_net_abort_pending(AjoNetRequest *request) {
	JSValue error = ajo_net_error(request->ctx, NULL, "This operation was aborted", 1);
	if (JS_IsException(error)) { error = JS_GetException(request->ctx); }
	ajo_net_settle(request, error, 1); }
static int ajo_net_body_add(AjoNetRequest *request, const uint8_t *data,
	size_t length) {
	if (length > request->max_body - request->body.length) {
		ajo_net_fail(request, "EBODYLIMIT", "response body limit exceeded"); return -1; }
	if (ajo_net_buffer_add(&request->body, data, length) < 0) {
		ajo_net_fail(request, "EPROTO", "cannot buffer response body"); return -1; }
	return 0; }
static JSValue ajo_net_response(AjoNetRequest *request) {
	JSContext *ctx = request->ctx; JSValue object = JS_NewObject(ctx);
	if (JS_IsException(object) ||
		ajo_net_set(ctx, object, "status", JS_NewInt32(ctx, request->status)) < 0 ||
		ajo_net_set(ctx, object, "reason", JS_NewString(ctx, request->reason)) < 0 ||
		ajo_net_set(ctx, object, "headers", JS_DupValue(ctx, request->headers)) < 0 ||
		ajo_net_set(ctx, object, "body", JS_NewUint8ArrayCopy(ctx,
			request->body.data, request->body.length)) < 0) {
		JS_FreeValue(ctx, object); return JS_EXCEPTION; }
	return object; }
static void ajo_net_succeed(AjoNetRequest *request) {
	JSValue response = ajo_net_response(request);
	if (JS_IsException(response)) {
		response = JS_GetException(request->ctx); ajo_net_settle(request, response, 1);
	} else { ajo_net_settle(request, response, 0); } }
static ssize_t ajo_net_crlf(const uint8_t *data, size_t length) {
	size_t index;
	for (index = 0; index + 1 < length; index++) {
		if (data[index] == '\r' && data[index + 1] == '\n') { return (ssize_t)index; } }
	return -1; }
static void ajo_net_consume(AjoNetRequest *request, size_t length) {
	memmove(request->input, request->input + length, request->input_length - length);
	request->input_length -= length; }
static int ajo_net_decimal(const char *text, size_t *output) {
	size_t value = 0;
	if (!*text) { return -1; }
	for (; *text; text++) {
		unsigned digit = (unsigned)(*text - '0');
		if (digit > 9 || value > (SIZE_MAX - digit) / 10) { return -1; }
		value = value * 10 + digit; }
	*output = value; return 0; }
static int ajo_net_header_pair(JSContext *ctx, JSValueConst headers,
	uint32_t index, const char *name, const char *value) {
	JSValue pair = JS_NewArray(ctx);
	if (JS_IsException(pair) || JS_SetPropertyUint32(ctx, pair, 0, JS_NewString(ctx, name)) < 0 ||
		JS_SetPropertyUint32(ctx, pair, 1, JS_NewString(ctx, value)) < 0) { JS_FreeValue(ctx, pair); return -1; }
	return JS_SetPropertyUint32(ctx, headers, index, pair); /* Consumes pair. */ }
static int ajo_net_parse_head(AjoNetRequest *request) {
	char *cursor, *next, *line, *reason, *space; size_t marker, body_at;
	int content = 0, transfer = 0; uint32_t count = 0;
	for (marker = 0; marker + 3 < request->input_length; marker++) {
		if (!memcmp(request->input + marker, "\r\n\r\n", 4)) { break; } }
	if (marker + 3 >= request->input_length) {
		if (request->input_length == AJO_NET_HEAD_CAP) {
			ajo_net_fail(request, "EPROTO", "response headers exceed 32 KiB"); return -1; }
		return 0; }
	/* Terminate after the last header's CRLF (marker + 2), not at marker:
	   the terminator's first CRLF is also the final header's line ending. */
	body_at = marker + 4; request->input[marker + 2] = 0;
	line = (char *)request->input; next = strstr(line, "\r\n");
	if (!next) { goto malformed; }
	*next = 0;
	if (memcmp(line, "HTTP/1.", 7) || (line[7] != '0' && line[7] != '1') ||
		line[8] != ' ' || strlen(line) < 12 ||
		line[9] < '1' || line[9] > '9' || line[10] < '0' || line[10] > '9' ||
		line[11] < '0' || line[11] > '9' || (line[12] && line[12] != ' ')) { goto malformed; }
	request->status = (line[9] - '0') * 100 + (line[10] - '0') * 10 + line[11] - '0';
	reason = line[12] ? line + 13 : line + 12;
	for (cursor = reason; *cursor; cursor++) {
		if ((unsigned char)*cursor < 32 || (unsigned char)*cursor == 127) { goto malformed; } }
	request->reason = strdup(reason);
	request->headers = JS_NewArray(request->ctx);
	if (!request->reason || JS_IsException(request->headers)) { goto memory; }
	for (cursor = next + 2; cursor < (char *)request->input + marker;
		cursor = next + 2) {
		char *colon;
		next = strstr(cursor, "\r\n");
		if (!next || next > (char *)request->input + marker) { goto malformed; }
		*next = 0; colon = strchr(cursor, ':');
		if (!colon || colon == cursor) { goto malformed; }
		*colon++ = 0;
		if (!ajo_net_token(cursor)) { goto malformed; }
		while (*colon == ' ' || *colon == '\t') { colon++; }
		space = colon + strlen(colon);
		while (space > colon && (space[-1] == ' ' || space[-1] == '\t')) { *--space = 0; }
		for (space = colon; *space; space++) {
			if (((unsigned char)*space < 32 && *space != '\t') || *space == 127) { goto malformed; } }
		if (ajo_net_header_pair(request->ctx, request->headers, count++, cursor, colon) < 0) {
			goto memory; }
		if (!strcasecmp(cursor, "content-length")) {
			if (content++ || ajo_net_decimal(colon, &request->expected) < 0) { goto malformed; }
		} else if (!strcasecmp(cursor, "transfer-encoding")) {
			if (transfer++ || strcasecmp(colon, "chunked")) { goto malformed; } } }
	if (content && transfer) { goto malformed; }
	ajo_net_consume(request, body_at);
	if (!strcasecmp(request->method, "HEAD") || request->status == 204 || request->status == 304) {
		ajo_net_succeed(request); return -1; }
	if (request->status >= 100 && request->status < 200) {
		if (request->status == 101) { goto malformed; }
		free(request->reason); request->reason = NULL; JS_FreeValue(request->ctx, request->headers);
		request->headers = JS_UNDEFINED; request->state = AJO_NET_HEAD; return ajo_net_parse_head(request); }
	request->body_kind = transfer ? AJO_NET_CHUNKED : content ? AJO_NET_LENGTH : AJO_NET_EOF;
	request->chunk_state = AJO_NET_CHUNK_SIZE; request->state = AJO_NET_BODY;
	if (content && request->expected > request->max_body) {
		ajo_net_fail(request, "EBODYLIMIT", "response body limit exceeded"); return -1; }
	if (content && !request->expected) { ajo_net_succeed(request); return -1; }
	return 1;
memory:
	if (JS_HasException(request->ctx)) {
		JSValue error = JS_GetException(request->ctx); JS_FreeValue(request->ctx, error); }
	ajo_net_fail(request, "EPROTO", "cannot parse response headers"); return -1;
malformed:
	ajo_net_fail(request, "EPROTO", "malformed HTTP response"); return -1;
}
static int ajo_net_body_drive(AjoNetRequest *request) {
	while (request->input_length) {
		if (request->body_kind == AJO_NET_LENGTH) {
			size_t left = request->expected - request->body.length;
			size_t take = request->input_length < left ? request->input_length : left;
			if (ajo_net_body_add(request, request->input, take) < 0) { return -1; }
			ajo_net_consume(request, take);
			if (request->body.length == request->expected) {
				ajo_net_succeed(request); return -1; }
		} else if (request->body_kind == AJO_NET_EOF) {
			if (ajo_net_body_add(request, request->input, request->input_length) < 0) {
				return -1; }
			request->input_length = 0;
		} else if (request->chunk_state == AJO_NET_CHUNK_SIZE) {
			ssize_t end = ajo_net_crlf(request->input, request->input_length);
			size_t index, size = 0;
			if (end < 0) { return 0; }
			if (!end) { goto malformed; }
			for (index = 0; index < (size_t)end && request->input[index] != ';'; index++) {
				int digit = request->input[index] >= '0' && request->input[index] <= '9' ? request->input[index] - '0' :
					request->input[index] >= 'a' && request->input[index] <= 'f' ? request->input[index] - 'a' + 10 :
					request->input[index] >= 'A' && request->input[index] <= 'F' ? request->input[index] - 'A' + 10 : -1;
				if (digit < 0 || size > (SIZE_MAX - (size_t)digit) / 16) { goto malformed; }
				size = size * 16 + (size_t)digit; }
			if (!index) { goto malformed; }
			if (size > request->max_body - request->body.length) {
				ajo_net_fail(request, "EBODYLIMIT", "response body limit exceeded"); return -1; }
			ajo_net_consume(request, (size_t)end + 2); request->chunk_left = size;
			request->chunk_state = size ? AJO_NET_CHUNK_DATA : AJO_NET_CHUNK_TRAILER;
		} else if (request->chunk_state == AJO_NET_CHUNK_DATA) {
			size_t take = request->input_length < request->chunk_left ?
				request->input_length : request->chunk_left;
			if (ajo_net_body_add(request, request->input, take) < 0) { return -1; }
			ajo_net_consume(request, take); request->chunk_left -= take;
			if (!request->chunk_left) { request->chunk_state = AJO_NET_CHUNK_CRLF; }
		} else if (request->chunk_state == AJO_NET_CHUNK_CRLF) {
			if (request->input_length < 2) { return 0; }
			if (request->input[0] != '\r' || request->input[1] != '\n') { goto malformed; }
			ajo_net_consume(request, 2); request->chunk_state = AJO_NET_CHUNK_SIZE;
		} else {
			ssize_t end = ajo_net_crlf(request->input, request->input_length);
			char *colon;
			if (end < 0) { return 0; }
			if (end) { request->input[end] = 0; colon = strchr((char *)request->input, ':');
				if (!colon || colon == (char *)request->input) { goto malformed; }
				*colon++ = 0; if (!ajo_net_token((char *)request->input) || !ajo_net_field(colon, 1)) { goto malformed; } }
			ajo_net_consume(request, (size_t)end + 2);
			if (!end) { ajo_net_succeed(request); return -1; }
		} }
	return 0;
malformed:
	ajo_net_fail(request, "EPROTO", "malformed chunked response"); return -1;
}
static int ajo_net_send(void *opaque, const unsigned char *data, size_t length) {
	AjoNetRequest *request = opaque; ssize_t count;
	do { count = send(request->fd, data, length, MSG_NOSIGNAL); }
	while (count < 0 && errno == EINTR);
	if (count >= 0) { return (int)count; }
	if (errno == EAGAIN || errno == EWOULDBLOCK) { return MBEDTLS_ERR_SSL_WANT_WRITE; }
	return MBEDTLS_ERR_NET_SEND_FAILED; }
static int ajo_net_receive(void *opaque, unsigned char *data, size_t length) {
	AjoNetRequest *request = opaque; ssize_t count;
	do { count = recv(request->fd, data, length, 0); }
	while (count < 0 && errno == EINTR);
	if (count >= 0) { return (int)count; }
	if (errno == EAGAIN || errno == EWOULDBLOCK) { return MBEDTLS_ERR_SSL_WANT_READ; }
	return MBEDTLS_ERR_NET_RECV_FAILED; }
static int ajo_net_want(AjoNetRequest *request, int code) {
	if (code == MBEDTLS_ERR_SSL_WANT_READ) { return ajo_net_watch(request, EPOLLIN | EPOLLRDHUP); }
	if (code == MBEDTLS_ERR_SSL_WANT_WRITE) { return ajo_net_watch(request, EPOLLOUT | EPOLLRDHUP); }
	return 1; }
static int ajo_net_tls_start(AjoNetRequest *request) {
	const char *path; int code;
	if (!ajo_net_psa_ready) {
		if (psa_crypto_init() != PSA_SUCCESS) { return -1; }
		ajo_net_psa_ready = 1; }
	if (!ajo_net_ca_state) {
		mbedtls_x509_crt_init(&ajo_net_ca);
		path = getenv("AJO_CA_FILE");
		if (!path) { path = "/etc/ssl/certs/ca-certificates.crt"; }
		ajo_net_ca_state = mbedtls_x509_crt_parse_file(&ajo_net_ca, path) < 0 ? -1 : 1; }
	if (ajo_net_ca_state < 0) { return -1; }
	mbedtls_ssl_init(&request->ssl); mbedtls_ssl_config_init(&request->config);
	request->tls_ready = 1;
	code = mbedtls_ssl_config_defaults(&request->config, MBEDTLS_SSL_IS_CLIENT,
		MBEDTLS_SSL_TRANSPORT_STREAM, MBEDTLS_SSL_PRESET_DEFAULT);
	if (code < 0) { return -1; }
	/* mbedTLS 4.x uses the initialized PSA RNG internally; ssl_conf_rng is gone. */
	mbedtls_ssl_conf_authmode(&request->config, MBEDTLS_SSL_VERIFY_REQUIRED);
	mbedtls_ssl_conf_ca_chain(&request->config, &ajo_net_ca, NULL);
	if (mbedtls_ssl_setup(&request->ssl, &request->config) < 0 ||
		mbedtls_ssl_set_hostname(&request->ssl, request->host) < 0) { return -1; }
	mbedtls_ssl_set_bio(&request->ssl, request, ajo_net_send, ajo_net_receive, NULL);
	return 0; }
static int ajo_net_read(AjoNetRequest *request, uint8_t *data, size_t length) {
	if (request->tls) { return mbedtls_ssl_read(&request->ssl, data, length); }
	return ajo_net_receive(request, data, length); }
static int ajo_net_write(AjoNetRequest *request, const uint8_t *data, size_t length) {
	if (request->tls) { return mbedtls_ssl_write(&request->ssl, data, length); }
	return ajo_net_send(request, data, length); }
static void ajo_net_drive(AjoNetRequest *request) {
	int code;
	if (request->state == AJO_NET_TLS) {
		code = mbedtls_ssl_handshake(&request->ssl);
		if (code) {
			if (ajo_net_want(request, code) == 0) { return; }
			ajo_net_fail(request, "ETLS", "TLS handshake or verification failed"); return; }
		if (mbedtls_ssl_get_verify_result(&request->ssl)) {
			ajo_net_fail(request, "ETLS", "TLS certificate verification failed"); return; }
		request->state = AJO_NET_WRITE; }
	while (request->state == AJO_NET_WRITE && request->write_offset < request->write.length) {
		code = ajo_net_write(request, request->write.data + request->write_offset,
			request->write.length - request->write_offset);
		if (code > 0) { request->write_offset += (size_t)code; continue; }
		if (ajo_net_want(request, code) == 0) { return; }
		ajo_net_fail(request, "ECONNECT", "request write failed"); return; }
	if (request->state == AJO_NET_WRITE) {
		request->state = AJO_NET_HEAD; request->input_length = 0; }
	for (;;) {
		if (request->state == AJO_NET_BODY && ajo_net_body_drive(request) < 0) { return; }
		if (request->input_length == AJO_NET_HEAD_CAP) {
			ajo_net_fail(request, "EPROTO", "response framing exceeds 32 KiB"); return; }
		code = ajo_net_read(request, request->input + request->input_length,
			AJO_NET_HEAD_CAP - request->input_length);
		if (code > 0) {
			request->input_length += (size_t)code;
			if (request->state == AJO_NET_HEAD) {
				code = ajo_net_parse_head(request);
				if (code < 0) { return; } }
			continue; }
		if (request->tls && code == MBEDTLS_ERR_SSL_RECEIVED_NEW_SESSION_TICKET) {
			continue; } /* TLS 1.3 post-handshake ticket: informational, keep reading. */
		if (request->tls && code == MBEDTLS_ERR_SSL_PEER_CLOSE_NOTIFY) { code = 0; }
		if (!code) {
			if (request->state == AJO_NET_BODY && request->body_kind == AJO_NET_EOF) {
				ajo_net_succeed(request);
			} else { ajo_net_fail(request, "EPROTO", "truncated HTTP response"); }
			return; }
		if (ajo_net_want(request, code) == 0) { return; }
		{ char detail[48];
			snprintf(detail, sizeof(detail), "response read failed (-0x%04x)", (unsigned)-code);
			ajo_net_fail(request, "EPROTO", detail); } return; } }
static void ajo_net_connected(AjoNetRequest *request) {
	ajo_net_timer_clear(request);
	if (request->addresses) {
		freeaddrinfo(request->addresses); request->addresses = request->address = NULL; }
	if (request->tls) {
		if (ajo_net_tls_start(request) < 0) {
			ajo_net_fail(request, "ETLS", "cannot initialize TLS"); return; }
		request->state = AJO_NET_TLS;
	} else { request->state = AJO_NET_WRITE; }
	ajo_net_drive(request); }
static JSValue ajo_net_timeout(JSContext *ctx, JSValueConst this_value,
	int argc, JSValueConst *argv, int magic, JSValueConst *data) {
	AjoNetRequest *request = JS_GetOpaque(data[0], ajo_net_handle_class);
	(void)ctx; (void)this_value; (void)argc; (void)argv; (void)magic;
	if (!request || request->state != AJO_NET_CONNECT) { return JS_UNDEFINED; }
	JS_FreeValue(request->ctx, request->timer); request->timer = JS_UNDEFINED;
	if (request->watching) {
		ajo_loop_del_fd(request->loop, request->fd); request->watching = 0; }
	close(request->fd); request->fd = -1; ajo_net_connect_next(request);
	return JS_UNDEFINED; }
static int ajo_net_timer_start(AjoNetRequest *request) {
	JSValue global = JS_GetGlobalObject(request->ctx), set, callback, delay, result;
	if (JS_IsException(global)) { return -1; }
	set = JS_GetPropertyStr(request->ctx, global, "setTimeout");
	callback = JS_NewCFunctionData2(request->ctx, ajo_net_timeout, "netTimeout",
		0, 0, 1, (JSValueConst *)&request->handle);
	delay = JS_NewInt32(request->ctx, request->connect_timeout);
	if (JS_IsException(set) || JS_IsException(callback) || JS_IsException(delay)) {
		JS_FreeValue(request->ctx, set); JS_FreeValue(request->ctx, callback);
		JS_FreeValue(request->ctx, delay); JS_FreeValue(request->ctx, global); return -1; }
	{ JSValueConst arguments[2] = { callback, delay };
		result = JS_Call(request->ctx, set, global, 2, arguments); }
	JS_FreeValue(request->ctx, set); JS_FreeValue(request->ctx, callback);
	JS_FreeValue(request->ctx, delay); JS_FreeValue(request->ctx, global);
	if (JS_IsException(result)) { return -1; }
	request->timer = result; return 0; }
/* The overall deadline covers the whole request -- DNS, connect, TLS, write
   and read -- so a server that connects then stalls (slow drip, endless 1xx,
   deadlocked write) cannot hang the fetch forever pinning an fd and heap. */
static JSValue ajo_net_expire(JSContext *ctx, JSValueConst this_value,
	int argc, JSValueConst *argv, int magic, JSValueConst *data) {
	AjoNetRequest *request = JS_GetOpaque(data[0], ajo_net_handle_class);
	(void)ctx; (void)this_value; (void)argc; (void)argv; (void)magic;
	if (!request) { return JS_UNDEFINED; }
	JS_FreeValue(request->ctx, request->deadline); request->deadline = JS_UNDEFINED;
	ajo_net_fail(request, "ETIMEDOUT", "request timed out");
	return JS_UNDEFINED; }
static int ajo_net_deadline_start(AjoNetRequest *request) {
	JSValue global = JS_GetGlobalObject(request->ctx), set, callback, delay, result;
	if (JS_IsException(global)) { return -1; }
	set = JS_GetPropertyStr(request->ctx, global, "setTimeout");
	callback = JS_NewCFunctionData2(request->ctx, ajo_net_expire, "netDeadline",
		0, 0, 1, (JSValueConst *)&request->handle);
	delay = JS_NewInt32(request->ctx, request->overall_timeout);
	if (JS_IsException(set) || JS_IsException(callback) || JS_IsException(delay)) {
		JS_FreeValue(request->ctx, set); JS_FreeValue(request->ctx, callback);
		JS_FreeValue(request->ctx, delay); JS_FreeValue(request->ctx, global); return -1; }
	{ JSValueConst arguments[2] = { callback, delay };
		result = JS_Call(request->ctx, set, global, 2, arguments); }
	JS_FreeValue(request->ctx, set); JS_FreeValue(request->ctx, callback);
	JS_FreeValue(request->ctx, delay); JS_FreeValue(request->ctx, global);
	if (JS_IsException(result)) { return -1; }
	request->deadline = result; return 0; }
static void ajo_net_connect_next(AjoNetRequest *request) {
	for (request->address = request->address ? request->address->ai_next : request->addresses;
		request->address; request->address = request->address->ai_next) {
		if (!ajo_net_address_global(request->address->ai_addr)) {
			request->destination_blocked = 1; continue;
		}
		request->destination_attempted = 1;
		request->fd = socket(request->address->ai_family,
			SOCK_STREAM | SOCK_NONBLOCK | SOCK_CLOEXEC, request->address->ai_protocol);
		if (request->fd < 0) { continue; }
		if (!connect(request->fd, request->address->ai_addr, request->address->ai_addrlen)) {
			ajo_net_connected(request); return; }
		if (errno == EINPROGRESS) {
			request->state = AJO_NET_CONNECT;
			if (ajo_net_timer_start(request) == 0 &&
				ajo_net_watch(request, EPOLLOUT | EPOLLRDHUP) == 0) { return; }
			ajo_net_timer_clear(request); }
		close(request->fd); request->fd = -1; }
	ajo_net_fail(request, "ECONNECT", request->destination_blocked &&
		!request->destination_attempted ?
		"destination address is not global unicast" : "all connection attempts failed"); }
static void ajo_net_ready(AjoLoop *loop, int fd, int events, void *opaque) {
	AjoNetRequest *request = opaque; int error = 0; socklen_t length = sizeof(error);
	(void)loop; (void)fd;
	if (request->state == AJO_NET_CONNECT) {
		if (getsockopt(request->fd, SOL_SOCKET, SO_ERROR, &error, &length) < 0) {
			error = errno; }
		if (!error && (events & EPOLLOUT)) { ajo_net_connected(request); return; }
		ajo_net_timer_clear(request);
		if (request->watching) {
			ajo_loop_del_fd(request->loop, request->fd); request->watching = 0; }
		close(request->fd); request->fd = -1; ajo_net_connect_next(request); return;
	}
	ajo_net_drive(request); }
static void *ajo_net_resolve(void *opaque) {
	AjoNetRequest *request = opaque; struct addrinfo hints = {0};
	hints.ai_family = AF_UNSPEC; hints.ai_socktype = SOCK_STREAM;
	hints.ai_flags = AI_NUMERICSERV;
	request->dns_code = getaddrinfo(request->host, request->service, &hints,
		&request->addresses);
	return request; }
static void ajo_net_resolved(JSContext *ctx, void *opaque, void *result) {
	AjoNetRequest *request = opaque; (void)ctx; (void)result;
	request->dns_pending = 0;
	if (request->dead) { ajo_net_native_free(request); return; }
	if (request->dns_code || !request->addresses) {
		ajo_net_fail(request, "EDNS", "host resolution failed"); return; }
	ajo_net_connect_next(request); }
static int ajo_net_headers(JSContext *ctx, JSValueConst value,
	AjoNetBuffer *output) {
	int64_t count, index;
	if (!JS_IsArray(value) || JS_GetLength(ctx, value, &count) < 0) {
		JS_ThrowTypeError(ctx, "headers must be an array of pairs"); return -1; }
	for (index = 0; index < count; index++) {
		JSValue pair = JS_GetPropertyInt64(ctx, value, index), name = JS_UNDEFINED,
			item = JS_UNDEFINED; int64_t length; char *header = NULL, *text = NULL;
		if (JS_IsException(pair)) { return -1; }
		if (!JS_IsArray(pair) || JS_GetLength(ctx, pair, &length) < 0 || length != 2) {
			JS_FreeValue(ctx, pair); JS_ThrowTypeError(ctx, "headers must contain string pairs"); return -1; }
		name = JS_GetPropertyInt64(ctx, pair, 0); item = JS_GetPropertyInt64(ctx, pair, 1);
		if (JS_IsException(name) || JS_IsException(item) ||
			ajo_net_text(ctx, name, "header name", &header) < 0 ||
			ajo_net_text(ctx, item, "header value", &text) < 0) {
			free(header); free(text); JS_FreeValue(ctx, name); JS_FreeValue(ctx, item);
			JS_FreeValue(ctx, pair); return -1; }
		if (!ajo_net_token(header) || !ajo_net_field(text, 1)) {
			free(header); free(text); JS_FreeValue(ctx, name); JS_FreeValue(ctx, item);
			JS_FreeValue(ctx, pair); JS_ThrowTypeError(ctx, "invalid request header"); return -1; }
		if (ajo_net_reserved_header(header)) {
			JS_ThrowTypeError(ctx, "request header is reserved: %s", header);
			free(header); free(text); JS_FreeValue(ctx, name); JS_FreeValue(ctx, item);
			JS_FreeValue(ctx, pair); return -1; }
		if (ajo_net_buffer_text(output, header) < 0 || ajo_net_buffer_text(output, ": ") < 0 ||
			ajo_net_buffer_text(output, text) < 0 || ajo_net_buffer_text(output, "\r\n") < 0) {
			free(header); free(text); JS_FreeValue(ctx, name); JS_FreeValue(ctx, item);
			JS_FreeValue(ctx, pair); JS_ThrowOutOfMemory(ctx); return -1; }
		free(header); free(text); JS_FreeValue(ctx, name); JS_FreeValue(ctx, item);
		JS_FreeValue(ctx, pair); }
	return 0; }
static int ajo_net_options(JSContext *ctx, JSValueConst options,
	AjoNetRequest *request) {
	JSValue host = JS_UNDEFINED, port = JS_UNDEFINED, tls = JS_UNDEFINED;
	JSValue method = JS_UNDEFINED, path = JS_UNDEFINED, headers = JS_UNDEFINED;
	JSValue body = JS_UNDEFINED; double port_number, maximum, timeout, deadline_ms;
	const char *body_text = NULL; const uint8_t *body_bytes = NULL;
	size_t body_length = 0; int body_present, default_port, failed = -1; char line[64]; int length;
	if (!JS_IsObject(options) || JS_IsArray(options) || JS_IsFunction(ctx, options)) {
		return JS_ThrowTypeError(ctx, "request options must be a plain object"), -1; }
	host = JS_GetPropertyStr(ctx, options, "host"); port = JS_GetPropertyStr(ctx, options, "port");
	tls = JS_GetPropertyStr(ctx, options, "tls"); method = JS_GetPropertyStr(ctx, options, "method");
	path = JS_GetPropertyStr(ctx, options, "path"); headers = JS_GetPropertyStr(ctx, options, "headers");
	body = JS_GetPropertyStr(ctx, options, "body");
	if (JS_IsException(host) || JS_IsException(port) || JS_IsException(tls) ||
		JS_IsException(method) || JS_IsException(path) || JS_IsException(headers) ||
		JS_IsException(body)) { goto done; }
	if (ajo_net_text(ctx, host, "host", &request->host) < 0 || !*request->host || !ajo_net_field(request->host, 0)) {
		if (!JS_HasException(ctx)) { JS_ThrowTypeError(ctx, "host is invalid"); }
		goto done; }
	if (!JS_IsNumber(port) || JS_ToFloat64(ctx, &port_number, port) < 0 ||
		!isfinite(port_number) || floor(port_number) != port_number ||
		port_number < 1 || port_number > 65535) {
		JS_ThrowTypeError(ctx, "port must be an integer from 1 to 65535"); goto done; }
	if (!JS_IsBool(tls)) { JS_ThrowTypeError(ctx, "tls must be a boolean"); goto done; }
	request->tls = JS_ToBool(ctx, tls);
	if (ajo_net_text(ctx, method, "method", &request->method) < 0 ||
		!ajo_net_token(request->method)) {
		if (!JS_HasException(ctx)) { JS_ThrowTypeError(ctx, "method is invalid"); }
		goto done; }
	{ char *target = NULL; size_t index;
		if (ajo_net_text(ctx, path, "path", &target) < 0) { goto done; }
		if (target[0] != '/') { free(target); JS_ThrowTypeError(ctx, "path must start with '/'"); goto done; }
		for (index = 0; target[index]; index++) {
			if ((unsigned char)target[index] <= 32 || (unsigned char)target[index] == 127) {
				free(target); JS_ThrowTypeError(ctx, "path contains invalid bytes"); goto done; } }
		if (ajo_net_buffer_text(&request->write, request->method) < 0 ||
			ajo_net_buffer_text(&request->write, " ") < 0 ||
			ajo_net_buffer_text(&request->write, target) < 0 ||
			ajo_net_buffer_text(&request->write, " HTTP/1.1\r\n") < 0) {
			free(target);
			JS_ThrowOutOfMemory(ctx); goto done; }
		free(target); }
	default_port = (request->tls && port_number == 443) || (!request->tls && port_number == 80);
	if (ajo_net_buffer_text(&request->write, "Host: ") < 0 ||
		(strchr(request->host, ':') && ajo_net_buffer_text(&request->write, "[") < 0) ||
		ajo_net_buffer_text(&request->write, request->host) < 0 ||
		(strchr(request->host, ':') && ajo_net_buffer_text(&request->write, "]") < 0)) {
		JS_ThrowOutOfMemory(ctx); goto done; }
	if (!default_port) {
		length = snprintf(line, sizeof(line), ":%d", (int)port_number);
		if (length < 0 || (size_t)length >= sizeof(line) ||
			ajo_net_buffer_add(&request->write, line, (size_t)length) < 0) {
			JS_ThrowOutOfMemory(ctx); goto done; } }
	if (ajo_net_buffer_text(&request->write, "\r\n") < 0 ||
		ajo_net_headers(ctx, headers, &request->write) < 0) { goto done; }
	body_present = !JS_IsUndefined(body);
	if (JS_IsString(body)) {
		body_text = JS_ToCStringLen(ctx, &body_length, body); body_bytes = (const uint8_t *)body_text;
		if (!body_text) { goto done; }
	} else if (JS_GetTypedArrayType(body) == JS_TYPED_ARRAY_UINT8) {
		body_bytes = JS_GetUint8Array(ctx, &body_length, body);
		if (!body_bytes && body_length) { goto done; }
	} else if (body_present) { JS_ThrowTypeError(ctx, "body must be a string or Uint8Array"); goto done; }
	if (body_present) {
		length = snprintf(line, sizeof(line), "Content-Length: %zu\r\n", body_length);
		if (length < 0 || (size_t)length >= sizeof(line) ||
			ajo_net_buffer_add(&request->write, line, (size_t)length) < 0) {
			JS_ThrowOutOfMemory(ctx); goto done; } }
	if (ajo_net_buffer_text(&request->write,
		"Connection: close\r\nAccept-Encoding: identity\r\n\r\n") < 0 ||
		ajo_net_buffer_add(&request->write, body_bytes, body_length) < 0) {
		JS_ThrowOutOfMemory(ctx); goto done; }
	if (ajo_net_number(ctx, options, "maxBody", AJO_NET_BODY_DEFAULT,
		9007199254740991.0, &maximum) < 0 || ajo_net_number(ctx, options,
		"connectTimeoutMs", AJO_NET_CONNECT_DEFAULT, INT32_MAX, &timeout) < 0 ||
		ajo_net_number(ctx, options, "timeoutMs", AJO_NET_DEADLINE_DEFAULT,
		INT32_MAX, &deadline_ms) < 0) { goto done; }
	request->max_body = (size_t)maximum; request->connect_timeout = (int)timeout;
	request->overall_timeout = (int)deadline_ms;
	snprintf(request->service, sizeof(request->service), "%d", (int)port_number);
	failed = 0;
done:
	JS_FreeCString(ctx, body_text); JS_FreeValue(ctx, host); JS_FreeValue(ctx, port);
	JS_FreeValue(ctx, tls); JS_FreeValue(ctx, method); JS_FreeValue(ctx, path);
	JS_FreeValue(ctx, headers); JS_FreeValue(ctx, body); return failed; }
static JSValue ajo_net_abort(JSContext *ctx, JSValueConst this_value, int argc,
	JSValueConst *argv, int magic, JSValueConst *data) {
	AjoNetRequest *request = JS_GetOpaque(data[0], ajo_net_handle_class);
	(void)ctx; (void)this_value; (void)argc; (void)argv; (void)magic;
	/* NULL after either settlement makes abort-after-settle a strict no-op. */
	if (request) { ajo_net_abort_pending(request); }
	return JS_UNDEFINED; }
static JSValue ajo_net_request(JSContext *ctx, JSValueConst this_value, int argc,
	JSValueConst *argv, int magic, JSValueConst *data) {
	AjoNetModule *module = JS_GetOpaque(data[0], ajo_net_module_class);
	AjoNetRequest *request = NULL; JSValue functions[2] = { JS_UNDEFINED, JS_UNDEFINED };
	JSValue promise = JS_UNDEFINED, object = JS_UNDEFINED, abort = JS_UNDEFINED;
	(void)this_value; (void)magic;
	if (!module || argc != 1) { return JS_ThrowTypeError(ctx, "request requires options"); }
	request = calloc(1, sizeof(*request));
	if (!request) { return JS_ThrowOutOfMemory(ctx); }
	request->ctx = ctx; request->loop = JS_GetContextOpaque(ctx); request->pool = module->pool;
	request->fd = -1; request->handle = request->resolve = request->reject =
		request->timer = request->deadline = request->headers = JS_UNDEFINED;
	if (!request->loop || ajo_net_options(ctx, argv[0], request) < 0) { goto failed; }
	promise = JS_NewPromiseCapability(ctx, functions);
	request->handle = JS_NewObjectClass(ctx, ajo_net_handle_class);
	object = JS_NewObject(ctx);
	if (JS_IsException(promise) || JS_IsException(request->handle) ||
		JS_SetOpaque(request->handle, request) < 0 || JS_IsException(object)) { goto failed; }
	request->resolve = functions[0]; request->reject = functions[1];
	functions[0] = functions[1] = JS_UNDEFINED;
	abort = JS_NewCFunctionData2(ctx, ajo_net_abort, "abort", 0, 0, 1,
		(JSValueConst *)&request->handle);
	if (JS_IsException(abort) || ajo_net_put(ctx, object, "promise", &promise) < 0 ||
		ajo_net_put(ctx, object, "abort", &abort) < 0) { goto failed; }
	request->dns_pending = 1; request->state = AJO_NET_DNS;
	if (ajo_net_deadline_start(request) < 0) { JS_ThrowInternalError(ctx, "cannot arm request deadline"); goto failed; }
	if (ajo_pool_submit(request->pool, ajo_net_resolve, ajo_net_resolved, request) < 0) {
		request->dns_pending = 0; JS_ThrowInternalError(ctx, "cannot submit DNS lookup"); goto failed;
	}
	return object;
failed:
	if (request && !JS_IsUndefined(request->handle)) { JS_SetOpaque(request->handle, NULL); }
	JS_FreeValue(ctx, functions[0]); JS_FreeValue(ctx, functions[1]); JS_FreeValue(ctx, promise);
	JS_FreeValue(ctx, abort); JS_FreeValue(ctx, object);
	if (request) {
		JS_FreeValue(ctx, request->resolve); JS_FreeValue(ctx, request->reject);
		JS_FreeValue(ctx, request->headers); JS_FreeValue(ctx, request->handle);
		ajo_net_close(request); ajo_net_native_free(request);
	}
	return JS_EXCEPTION;
}
static void ajo_net_module_finalizer(JSRuntime *runtime, JSValueConst value) {
	AjoNetModule *module = JS_GetOpaque(value, ajo_net_module_class); (void)runtime;
	free(module); }
static void ajo_net_handle_finalizer(JSRuntime *runtime, JSValueConst value) {
	AjoNetRequest *request = JS_GetOpaque(value, ajo_net_handle_class);
	if (!request) { return; }
	JS_SetOpaque(value, NULL); request->handle = JS_UNDEFINED;
	JS_FreeValueRT(runtime, request->resolve); JS_FreeValueRT(runtime, request->reject); JS_FreeValueRT(runtime, request->timer); JS_FreeValueRT(runtime, request->deadline); JS_FreeValueRT(runtime, request->headers);
	if (request->dns_pending) { request->dead = 1; return; }
	/* A watching request only reaches its finalizer at runtime teardown,
	   after ajo_loop_free — do not touch the loop; closing the fd suffices. */
	if (request->fd >= 0) { close(request->fd); }
	if (request->tls_ready) { mbedtls_ssl_free(&request->ssl); mbedtls_ssl_config_free(&request->config); }
	ajo_net_native_free(request); }
static const JSClassDef ajo_net_handle_definition = { "AjoNetHandle", ajo_net_handle_finalizer, NULL, NULL, NULL };
static const JSClassDef ajo_net_module_definition = { "AjoNetModule", ajo_net_module_finalizer, NULL, NULL, NULL };
static int ajo_net_exports(JSContext *ctx, JSModuleDef *module) {
	JSValue holder = JS_GetModulePrivateValue(ctx, module), request; int result;
	if (JS_IsException(holder)) { return -1; }
	request = JS_NewCFunctionData2(ctx, ajo_net_request, AJO_NET_REQUEST_EXPORT,
		1, 0, 1, (JSValueConst *)&holder);
	if (JS_IsException(request)) { JS_FreeValue(ctx, holder); return -1; }
	result = JS_SetModuleExport(ctx, module, AJO_NET_REQUEST_EXPORT, request);
	if (result < 0) { JS_FreeValue(ctx, request); }
	JS_FreeValue(ctx, holder); return result; }
JSModuleDef *ajo_net_module_init(JSContext *ctx) {
	JSRuntime *runtime = JS_GetRuntime(ctx); AjoLoop *loop = JS_GetContextOpaque(ctx);
	AjoNetModule *state; JSModuleDef *module; JSValue holder; int code;
	if (!ajo_net_handle_class) { JS_NewClassID(runtime, &ajo_net_handle_class); }
	if (!ajo_net_module_class) { JS_NewClassID(runtime, &ajo_net_module_class); }
	if ((!JS_IsRegisteredClass(runtime, ajo_net_handle_class) &&
		JS_NewClass(runtime, ajo_net_handle_class, &ajo_net_handle_definition) < 0) ||
		(!JS_IsRegisteredClass(runtime, ajo_net_module_class) &&
		JS_NewClass(runtime, ajo_net_module_class, &ajo_net_module_definition) < 0)) { return NULL; }
	state = calloc(1, sizeof(*state));
	if (!state) { JS_ThrowOutOfMemory(ctx); return NULL; }
	state->pool = loop ? ajo_pool_shared(loop, ctx) : NULL;
	if (!state->pool) {
		code = errno ? errno : ENOMEM; free(state);
		JS_ThrowInternalError(ctx, "cannot create net worker pool: %s", strerror(code)); return NULL; }
	holder = JS_NewObjectClass(ctx, ajo_net_module_class);
	if (JS_IsException(holder) || JS_SetOpaque(holder, state) < 0) {
		JS_FreeValue(ctx, holder); free(state); return NULL; }
	module = JS_NewCModule(ctx, AJO_NET_MODULE, ajo_net_exports); if (!module) { JS_FreeValue(ctx, holder); return NULL; }
	JS_SetModulePrivateValue(ctx, module, holder); return module; }
