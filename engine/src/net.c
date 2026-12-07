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
#include "http1.h"
#include "loop.h"
#include "pool.h"
#include "modules.h"
#include "runtime.internal.h"
#define AJO_NET_BODY_DEFAULT (8 * 1024 * 1024)
#define AJO_NET_CONNECT_DEFAULT 10000
#define AJO_NET_DEADLINE_DEFAULT 300000
#define AJO_NET_HEAD_CAP (32 * 1024)
typedef enum { AJO_NET_DNS, AJO_NET_CONNECT, AJO_NET_TLS, AJO_NET_WRITE,
	AJO_NET_HEAD, AJO_NET_BODY } AjoNetState;
typedef enum { AJO_NET_LENGTH, AJO_NET_CHUNKED, AJO_NET_EOF } AjoNetBody;
typedef struct AjoNetRequest AjoNetRequest;
struct AjoNetRequest {
	AjoLoop *loop; JSContext *ctx; AjoNetState state;
	AjoNetBody body_kind; AjoChunk chunk;
	int fd, watching, tls, tls_ready, dead, dns_pending, dns_code, status;
	int connect_timeout, overall_timeout, destination_blocked, destination_attempted;
	int stream;
	size_t max_body, received, expected, write_offset;
	char *host, service[6], *method, *reason;
	struct addrinfo *addresses, *address;
	uint8_t input[AJO_NET_HEAD_CAP + 1]; size_t input_length;
	AjoBuffer write, body;
	JSValue handle, resolve, reject, timer, deadline, headers;
	mbedtls_ssl_context ssl; mbedtls_ssl_config config;
}; /* Owns native fields and every JSValue. */
static JSClassID ajo_net_handle_class;
static mbedtls_x509_crt ajo_net_ca;
static int ajo_net_ca_state;
static void ajo_net_ready(AjoLoop *, int, int, void *);
static void ajo_net_connect_next(AjoNetRequest *request);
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
	if (JS_IsUndefined(*slot)) { return; }
	if (ajo_loop_clear_timeout(request->ctx, *slot) < 0) { ajo_dump_exception(request->ctx); }
	JS_FreeValue(request->ctx, *slot); *slot = JS_UNDEFINED; }
static void ajo_net_timer_clear(AjoNetRequest *request) { ajo_net_timer_stop(request, &request->timer); }
static int ajo_net_unwatch(AjoNetRequest *request) {
	if (!request->watching) { return 0; }
	request->watching = 0;
	return ajo_loop_del_fd(request->loop, request->fd); }
static void ajo_net_close(AjoNetRequest *request) {
	ajo_net_timer_clear(request);
	ajo_net_timer_stop(request, &request->deadline);
	ajo_net_unwatch(request);
	if (request->fd >= 0) { close(request->fd); request->fd = -1; }
	if (request->tls_ready) {
		mbedtls_ssl_free(&request->ssl); mbedtls_ssl_config_free(&request->config);
		request->tls_ready = 0; } }
/* A changed nonzero mask is one EPOLL_CTL_MOD. Pausing or closing deletes it. */
static int ajo_net_watch(AjoNetRequest *request, int events) {
	if (events == request->watching) { return 0; }
	if (request->watching ? ajo_loop_mod_fd(request->loop, request->fd, events) < 0 :
		ajo_loop_add_fd(request->loop, request->fd, events, ajo_net_ready, request) < 0) { return -1; }
	request->watching = events; return 0; }
static void ajo_net_native_free(AjoNetRequest *request) {
	if (request->addresses) { freeaddrinfo(request->addresses); }
	free(request->host); free(request->method); free(request->reason);
	free(request->write.data); free(request->body.data); free(request); }
static JSValue ajo_net_error(JSContext *ctx, const char *code,
	const char *message, int aborting) {
	JSValue error = aborting ? ajo_error(ctx, "AbortError", message, JS_UNDEFINED) :
		JS_NewTypeError(ctx, "%s", message);
	if (JS_IsException(error)) { return error; }
	if (code && ajo_set(ctx, error, "code", JS_NewString(ctx, code)) < 0) {
		JS_FreeValue(ctx, error); return JS_EXCEPTION; }
	return error; }
/* Borrows the callback and its argument. Promise reactions run as jobs. */
static void ajo_net_call(JSContext *ctx, JSValueConst callback, JSValueConst value) {
	JSValue result = JS_Call(ctx, callback, JS_UNDEFINED, 1, &value);
	if (JS_IsException(result)) { ajo_dump_exception(ctx); }
	else { JS_FreeValue(ctx, result); } }
/* Consumes value and both owned capability functions. With no reader, only
   an idle stream error can arrive: keep the value on the private JS handle. */
static void ajo_net_reply(AjoNetRequest *request, JSValue value, int rejected) {
	JSContext *ctx = request->ctx;
	JSValue callback = rejected ? request->reject : request->resolve;
	JS_FreeValue(ctx, rejected ? request->resolve : request->reject);
	request->resolve = request->reject = JS_UNDEFINED;
	if (JS_IsUndefined(callback)) {
		if (ajo_set(ctx, request->handle, "result", value) < 0) { ajo_dump_exception(ctx); }
		return; }
	ajo_net_call(ctx, callback, value);
	JS_FreeValue(ctx, value); JS_FreeValue(ctx, callback); }
/* Consumes value. Detach before calling JS; DNS may still own the native allocation. */
static void ajo_net_settle(AjoNetRequest *request, JSValue value, int rejected) {
	JSContext *ctx = request->ctx;
	ajo_net_close(request); JS_SetOpaque(request->handle, NULL);
	ajo_net_reply(request, value, rejected);
	JS_FreeValue(ctx, request->headers); JS_FreeValue(ctx, request->handle);
	request->headers = request->handle = JS_UNDEFINED;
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
static void *ajo_net_adopt(JSRuntime *rt, void *opaque, void *ptr, size_t size) {
	(void)rt; (void)opaque;
	if (!size) { free(ptr); return NULL; }
	return realloc(ptr, size); }
/* Returns an owned view. Transfer the allocation as soon as the buffer
   adopts it, including when creating the view subsequently fails. */
static JSValue ajo_net_buffered(AjoNetRequest *request) {
	JSContext *ctx = request->ctx; JSValue arguments[3] = {JS_UNDEFINED, JS_UNDEFINED, JS_UNDEFINED}, view;
	if (!request->body.data) { return JS_NewUint8ArrayCopy(ctx, NULL, 0); }
	arguments[0] = JS_NewArrayBuffer(ctx, request->body.data, request->body.length,
		0, ajo_net_adopt, NULL, false);
	if (JS_IsException(arguments[0])) { return JS_EXCEPTION; }
	request->body = (AjoBuffer){0};
	view = JS_NewTypedArray(ctx, 3, (JSValueConst *)arguments, JS_TYPED_ARRAY_UINT8);
	JS_FreeValue(ctx, arguments[0]); return view; }
/* Returns owned metadata, with an adopted body only for buffered requests. */
static JSValue ajo_net_response(AjoNetRequest *request) {
	JSContext *ctx = request->ctx; JSValue object = JS_NewObject(ctx);
	if (JS_IsException(object)) { return object; }
	if (!request->stream) {
		JSValue body = ajo_net_buffered(request);
		if (JS_IsException(body) || ajo_set(ctx, object, "body", body) < 0) {
			JS_FreeValue(ctx, object); return JS_EXCEPTION; } }
	if (ajo_set(ctx, object, "status", JS_NewInt32(ctx, request->status)) < 0 ||
		ajo_set(ctx, object, "reason", JS_NewString(ctx, request->reason)) < 0 ||
		ajo_set(ctx, object, "headers", JS_DupValue(ctx, request->headers)) < 0) {
		JS_FreeValue(ctx, object); return JS_EXCEPTION; }
	return object; }
/* Consumes value. Pause before resolving: a then getter can reenter JS. */
static void ajo_net_deliver(AjoNetRequest *request, JSValue value, int finished) {
	if (JS_IsException(value)) { ajo_net_settle(request, JS_GetException(request->ctx), 1); }
	else if (finished) { ajo_net_settle(request, value, 0); }
	else if (ajo_net_unwatch(request) < 0) {
		JS_FreeValue(request->ctx, value); ajo_net_fail(request, "EPROTO", "cannot pause response read");
	} else { ajo_net_reply(request, value, 0); } }
static void ajo_net_succeed(AjoNetRequest *request) {
	ajo_net_deliver(request, request->stream ? JS_NULL : ajo_net_response(request), 1); }
static void ajo_net_consume(AjoNetRequest *request, size_t length) {
	memmove(request->input, request->input + length, request->input_length - length);
	request->input_length -= length; }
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
	if (!ajo_http_field(reason, strlen(reason), 0)) { goto malformed; }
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
		if (!ajo_http_token(cursor)) { goto malformed; }
		while (*colon == ' ' || *colon == '\t') { colon++; }
		space = colon + strlen(colon);
		while (space > colon && (space[-1] == ' ' || space[-1] == '\t')) { *--space = 0; }
		if (!ajo_http_field(colon, strlen(colon), 1)) { goto malformed; }
		if (ajo_net_header_pair(request->ctx, request->headers, count++, cursor, colon) < 0) {
			goto memory; }
		if (!strcasecmp(cursor, "content-length")) {
			if (content++ || ajo_http_decimal(colon, colon + strlen(colon), &request->expected) < 0) { goto malformed; }
		} else if (!strcasecmp(cursor, "transfer-encoding")) {
			if (transfer++ || strcasecmp(colon, "chunked")) { goto malformed; } } }
	if (content && transfer) { goto malformed; }
	ajo_net_consume(request, body_at);
	if (!strcasecmp(request->method, "HEAD") || request->status == 204 || request->status == 304) {
		content = 1; transfer = 0; request->expected = 0;
	} else if (request->status >= 100 && request->status < 200) {
		if (request->status == 101) { goto malformed; }
		free(request->reason); request->reason = NULL; JS_FreeValue(request->ctx, request->headers);
		request->headers = JS_UNDEFINED; request->state = AJO_NET_HEAD; return ajo_net_parse_head(request); }
	request->body_kind = transfer ? AJO_NET_CHUNKED : content ? AJO_NET_LENGTH : AJO_NET_EOF;
	request->chunk = (AjoChunk){AJO_CHUNK_SIZE, 0}; request->state = AJO_NET_BODY;
	if (content && request->expected > request->max_body) {
		ajo_net_fail(request, "EBODYLIMIT", "response body limit exceeded"); return -1; }
	if (request->stream) {
		/* result survives transport teardown: false before headers, then null
		   (EOF) or a single deferred error. No rejected promise while idle. */
		if (ajo_set(request->ctx, request->handle, "result", JS_NULL) < 0) { goto memory; }
		ajo_net_deliver(request, ajo_net_response(request), content && !request->expected);
		return -1; }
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
		size_t used = request->input_length;
		int finished = 0;
		if (request->body_kind == AJO_NET_CHUNKED) {
			AjoChunkStep step = ajo_chunk_step(&request->chunk, request->input,
				request->input_length, AJO_NET_HEAD_CAP, &used);
			if (step == AJO_STEP_MORE) { return 0; }
			if (step == AJO_STEP_MALFORMED) {
				ajo_net_fail(request, "EPROTO", "malformed chunked response"); return -1; }
			/* A size line: refuse a chunk the limit cannot hold before reading it. */
			if (step == AJO_STEP_FRAME) {
				if (request->chunk.left > request->max_body - request->received) { goto limit; }
				ajo_net_consume(request, used); continue; }
			if (step == AJO_STEP_DONE) { ajo_net_succeed(request); return -1; }
		} else if (request->body_kind == AJO_NET_LENGTH) {
			size_t left = request->expected - request->received;
			if (used >= left) { used = left; finished = 1; } }
		if (used > request->max_body - request->received) { goto limit; }
		request->received += used;
		if (request->stream) {
			JSValue bytes = JS_NewUint8ArrayCopy(request->ctx, request->input, used);
			ajo_net_consume(request, used);
			ajo_net_deliver(request, bytes, finished); return -1; }
		if (ajo_buffer_add(&request->body, request->input, used) < 0) {
			ajo_net_fail(request, "EPROTO", "cannot buffer response body"); return -1; }
		ajo_net_consume(request, used);
		if (finished) { ajo_net_succeed(request); return -1; } }
	return 0;
limit:
	ajo_net_fail(request, "EBODYLIMIT", "response body limit exceeded"); return -1; }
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
static void ajo_net_drive(AjoNetRequest *request, int plaintext_only) {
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
		/* The request bytes are on the wire; a large upload body must not sit
		   in memory for the whole response wait. */
		free(request->write.data); request->write = (AjoBuffer){0}; request->write_offset = 0;
		request->state = AJO_NET_HEAD; request->input_length = 0; }
	for (;;) {
		if (request->state == AJO_NET_BODY && ajo_net_body_drive(request) < 0) { return; }
		if (request->input_length == AJO_NET_HEAD_CAP) {
			ajo_net_fail(request, "EPROTO", "response framing exceeds 32 KiB"); return; }
		/* A retained TLS record can end in framing alone. Wait for epoll
		   before reading the next record from the socket. */
		if (plaintext_only && !mbedtls_ssl_get_bytes_avail(&request->ssl)) {
			code = MBEDTLS_ERR_SSL_WANT_READ;
		} else {
			code = ajo_net_read(request, request->input + request->input_length,
				AJO_NET_HEAD_CAP - request->input_length); }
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
	ajo_net_drive(request, 0); }
static JSValue ajo_net_timeout(JSContext *ctx, JSValueConst this_value,
	int argc, JSValueConst *argv, int magic, JSValueConst *data) {
	AjoNetRequest *request = JS_GetOpaque(data[0], ajo_net_handle_class);
	(void)ctx; (void)this_value; (void)argc; (void)argv; (void)magic;
	if (!request || request->state != AJO_NET_CONNECT) { return JS_UNDEFINED; }
	JS_FreeValue(request->ctx, request->timer); request->timer = JS_UNDEFINED;
	ajo_net_unwatch(request);
	close(request->fd); request->fd = -1; ajo_net_connect_next(request);
	return JS_UNDEFINED; }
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
/* Arms the empty timer slot with a callback bound to this request's handle. */
static int ajo_net_arm(AjoNetRequest *request, JSValue *slot, JSCFunctionData *callback, int delay) {
	JSValue function = JS_NewCFunctionData2(request->ctx, callback, "netTimer", 0, 0, 1,
		(JSValueConst *)&request->handle), result;
	if (JS_IsException(function)) { return -1; }
	result = ajo_loop_set_timeout(request->ctx, function, delay);
	JS_FreeValue(request->ctx, function);
	if (JS_IsException(result)) { return -1; }
	*slot = result; return 0; }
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
			if (ajo_net_arm(request, &request->timer, ajo_net_timeout, request->connect_timeout) == 0 &&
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
		ajo_net_unwatch(request);
		close(request->fd); request->fd = -1; ajo_net_connect_next(request); return;
	}
	ajo_net_drive(request, 0); }
static void ajo_net_resolve(void *opaque) {
	AjoNetRequest *request = opaque; struct addrinfo hints = {0};
	hints.ai_family = AF_UNSPEC; hints.ai_socktype = SOCK_STREAM;
	hints.ai_flags = AI_NUMERICSERV;
	request->dns_code = getaddrinfo(request->host, request->service, &hints,
		&request->addresses);
}
static void ajo_net_resolved(JSContext *ctx, void *opaque) {
	AjoNetRequest *request = opaque; (void)ctx;
	request->dns_pending = 0;
	if (request->dead) { ajo_net_native_free(request); return; }
	if (request->dns_code || !request->addresses) {
		ajo_net_fail(request, "EDNS", "host resolution failed"); return; }
	ajo_net_connect_next(request); }
static void ajo_net_discard(JSContext *ctx, void *opaque) {
	AjoNetRequest *request = opaque; (void)ctx;
	request->dns_pending = 0;
	if (!request->dead) {
		ajo_net_close(request);
		if (!JS_IsUndefined(request->handle)) { JS_SetOpaque(request->handle, NULL); }
		JS_FreeValue(request->ctx, request->resolve);
		JS_FreeValue(request->ctx, request->reject);
		JS_FreeValue(request->ctx, request->headers);
		JS_FreeValue(request->ctx, request->handle);
	}
	ajo_net_native_free(request);
}
static int ajo_net_headers(JSContext *ctx, JSValueConst value,
	AjoBuffer *output) {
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
		if (!ajo_http_token(header) || !ajo_http_field(text, strlen(text), 1)) {
			free(header); free(text); JS_FreeValue(ctx, name); JS_FreeValue(ctx, item);
			JS_FreeValue(ctx, pair); JS_ThrowTypeError(ctx, "invalid request header"); return -1; }
		if (ajo_net_reserved_header(header)) {
			JS_ThrowTypeError(ctx, "request header is reserved: %s", header);
			free(header); free(text); JS_FreeValue(ctx, name); JS_FreeValue(ctx, item);
			JS_FreeValue(ctx, pair); return -1; }
		if (ajo_buffer_text(output, header) < 0 || ajo_buffer_text(output, ": ") < 0 ||
			ajo_buffer_text(output, text) < 0 || ajo_buffer_text(output, "\r\n") < 0) {
			free(header); free(text); JS_FreeValue(ctx, name); JS_FreeValue(ctx, item);
			JS_FreeValue(ctx, pair); JS_ThrowOutOfMemory(ctx); return -1; }
		free(header); free(text); JS_FreeValue(ctx, name); JS_FreeValue(ctx, item);
		JS_FreeValue(ctx, pair); }
	return 0; }
static int ajo_net_options(JSContext *ctx, JSValueConst options,
	AjoNetRequest *request) {
	JSValue host = JS_UNDEFINED, port = JS_UNDEFINED, tls = JS_UNDEFINED;
	JSValue method = JS_UNDEFINED, path = JS_UNDEFINED, headers = JS_UNDEFINED;
	JSValue body = JS_UNDEFINED, stream = JS_UNDEFINED; double port_number, maximum, timeout, deadline_ms;
	const char *body_text = NULL; const uint8_t *body_bytes = NULL;
	size_t body_length = 0; int body_present, default_port, failed = -1; char line[64]; int length;
	if (!JS_IsObject(options) || JS_IsArray(options) || JS_IsFunction(ctx, options)) {
		return JS_ThrowTypeError(ctx, "request options must be a plain object"), -1; }
	host = JS_GetPropertyStr(ctx, options, "host"); port = JS_GetPropertyStr(ctx, options, "port");
	tls = JS_GetPropertyStr(ctx, options, "tls"); method = JS_GetPropertyStr(ctx, options, "method");
	path = JS_GetPropertyStr(ctx, options, "path"); headers = JS_GetPropertyStr(ctx, options, "headers");
	body = JS_GetPropertyStr(ctx, options, "body");
	stream = JS_GetPropertyStr(ctx, options, "stream");
	if (JS_IsException(host) || JS_IsException(port) || JS_IsException(tls) ||
		JS_IsException(method) || JS_IsException(path) || JS_IsException(headers) ||
		JS_IsException(body) || JS_IsException(stream)) { goto done; }
	if (!JS_IsUndefined(stream) && !JS_IsBool(stream)) {
		JS_ThrowTypeError(ctx, "stream must be a boolean"); goto done; }
	request->stream = JS_ToBool(ctx, stream);
	if (ajo_net_text(ctx, host, "host", &request->host) < 0 || !*request->host || !ajo_http_field(request->host, strlen(request->host), 0)) {
		if (!JS_HasException(ctx)) { JS_ThrowTypeError(ctx, "host is invalid"); }
		goto done; }
	if (!JS_IsNumber(port) || JS_ToFloat64(ctx, &port_number, port) < 0 ||
		!isfinite(port_number) || floor(port_number) != port_number ||
		port_number < 1 || port_number > 65535) {
		JS_ThrowTypeError(ctx, "port must be an integer from 1 to 65535"); goto done; }
	if (!JS_IsBool(tls)) { JS_ThrowTypeError(ctx, "tls must be a boolean"); goto done; }
	request->tls = JS_ToBool(ctx, tls);
	if (request->tls && ajo_psa_ready(ctx) < 0) { goto done; }
	if (ajo_net_text(ctx, method, "method", &request->method) < 0 ||
		!ajo_http_token(request->method)) {
		if (!JS_HasException(ctx)) { JS_ThrowTypeError(ctx, "method is invalid"); }
		goto done; }
	{ char *target = NULL; size_t index;
		if (ajo_net_text(ctx, path, "path", &target) < 0) { goto done; }
		if (target[0] != '/') { free(target); JS_ThrowTypeError(ctx, "path must start with '/'"); goto done; }
		for (index = 0; target[index]; index++) {
			if ((unsigned char)target[index] <= 32 || (unsigned char)target[index] == 127) {
				free(target); JS_ThrowTypeError(ctx, "path contains invalid bytes"); goto done; } }
		if (ajo_buffer_text(&request->write, request->method) < 0 ||
			ajo_buffer_text(&request->write, " ") < 0 ||
			ajo_buffer_text(&request->write, target) < 0 ||
			ajo_buffer_text(&request->write, " HTTP/1.1\r\n") < 0) {
			free(target);
			JS_ThrowOutOfMemory(ctx); goto done; }
		free(target); }
	default_port = (request->tls && port_number == 443) || (!request->tls && port_number == 80);
	if (ajo_buffer_text(&request->write, "Host: ") < 0 ||
		(strchr(request->host, ':') && ajo_buffer_text(&request->write, "[") < 0) ||
		ajo_buffer_text(&request->write, request->host) < 0 ||
		(strchr(request->host, ':') && ajo_buffer_text(&request->write, "]") < 0)) {
		JS_ThrowOutOfMemory(ctx); goto done; }
	if (!default_port) {
		length = snprintf(line, sizeof(line), ":%d", (int)port_number);
		if (length < 0 || (size_t)length >= sizeof(line) ||
			ajo_buffer_add(&request->write, line, (size_t)length) < 0) {
			JS_ThrowOutOfMemory(ctx); goto done; } }
	if (ajo_buffer_text(&request->write, "\r\n") < 0 ||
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
			ajo_buffer_add(&request->write, line, (size_t)length) < 0) {
			JS_ThrowOutOfMemory(ctx); goto done; } }
	if (ajo_buffer_text(&request->write,
		"Connection: close\r\nAccept-Encoding: identity\r\n\r\n") < 0 ||
		ajo_buffer_add(&request->write, body_bytes, body_length) < 0) {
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
	JS_FreeValue(ctx, headers); JS_FreeValue(ctx, body); JS_FreeValue(ctx, stream); return failed; }
static JSValue ajo_net_abort(JSContext *ctx, JSValueConst this_value, int argc,
	JSValueConst *argv, int magic, JSValueConst *data) {
	AjoNetRequest *request = JS_GetOpaque(data[0], ajo_net_handle_class);
	(void)ctx; (void)this_value; (void)argc; (void)argv; (void)magic;
	/* Detachment makes abort after terminal settlement a no-op. */
	if (request) { ajo_net_abort_pending(request); }
	return JS_UNDEFINED; }
/* Borrows callback arguments and handle. Returns an owned promise. The request
   owns its resolving functions until delivery and may be freed inside drive. */
static JSValue ajo_net_pull(JSContext *ctx, JSValueConst this_value, int argc,
	JSValueConst *argv, int magic, JSValueConst *data) {
	AjoNetRequest *request = JS_GetOpaque(data[0], ajo_net_handle_class);
	JSValue promise, functions[2], result;
	(void)this_value; (void)argc; (void)argv; (void)magic;
	if (request && request->state == AJO_NET_BODY && JS_IsUndefined(request->resolve)) {
		promise = JS_NewPromiseCapability(ctx, functions);
		if (JS_IsException(promise)) { return promise; }
		request->resolve = functions[0]; request->reject = functions[1];
		if (ajo_net_body_drive(request) < 0) { return promise; }
		/* Unread plaintext in the current TLS record cannot wake epoll. */
		if (request->tls && mbedtls_ssl_get_bytes_avail(&request->ssl)) { ajo_net_drive(request, 1); }
		else if (ajo_net_watch(request, EPOLLIN | EPOLLRDHUP) < 0) {
			ajo_net_fail(request, "EPROTO", "cannot watch response socket"); }
		return promise; }
	if (!request) {
		result = JS_GetPropertyStr(ctx, data[0], "result");
		if (JS_IsException(result)) { return result; }
		if (!JS_IsBool(result)) {
			promise = JS_NewSettledPromise(ctx, !JS_IsNull(result), result);
			if (!JS_IsNull(result) && !JS_IsException(promise) &&
				ajo_set(ctx, data[0], "result", JS_NULL) < 0) { ajo_dump_exception(ctx); }
			JS_FreeValue(ctx, result); return promise; }
		JS_FreeValue(ctx, result); }
	result = JS_NewTypeError(ctx, "%s", request && request->state == AJO_NET_BODY ?
		"response read already pending" : "response headers are not ready");
	if (JS_IsException(result)) { return result; }
	promise = JS_NewSettledPromise(ctx, true, result); JS_FreeValue(ctx, result); return promise; }
static JSValue ajo_net_request(JSContext *ctx, JSValueConst this_value, int argc,
	JSValueConst *argv) {
	AjoNetRequest *request = NULL; AjoPool *pool; JSValue functions[2] = { JS_UNDEFINED, JS_UNDEFINED };
	JSValue promise = JS_UNDEFINED, object = JS_UNDEFINED, abort = JS_UNDEFINED;
	(void)this_value;
	if (argc != 1) { return JS_ThrowTypeError(ctx, "request requires options"); }
	request = calloc(1, sizeof(*request));
	if (!request) { return JS_ThrowOutOfMemory(ctx); }
	request->ctx = ctx; request->loop = JS_GetContextOpaque(ctx);
	request->fd = -1; request->handle = request->resolve = request->reject =
		request->timer = request->deadline = request->headers = JS_UNDEFINED;
	if (ajo_net_options(ctx, argv[0], request) < 0) { goto failed; }
	promise = JS_NewPromiseCapability(ctx, functions);
	request->handle = JS_NewObjectClass(ctx, ajo_net_handle_class);
	object = JS_NewObject(ctx);
	if (JS_IsException(promise) || JS_IsException(request->handle) ||
		JS_SetOpaque(request->handle, request) < 0 || JS_IsException(object)) { goto failed; }
	request->resolve = functions[0]; request->reject = functions[1];
	functions[0] = functions[1] = JS_UNDEFINED;
	abort = JS_NewCFunctionData2(ctx, ajo_net_abort, "abort", 0, 0, 1,
		(JSValueConst *)&request->handle);
	if (JS_IsException(abort) || ajo_put(ctx, object, "promise", &promise) < 0 ||
		ajo_put(ctx, object, "abort", &abort) < 0) { goto failed; }
	if (request->stream) {
		JSValue read = JS_NewCFunctionData2(ctx, ajo_net_pull, "read", 0, 0, 1,
			(JSValueConst *)&request->handle);
		if (JS_IsException(read) || ajo_set(ctx, object, "read", read) < 0 ||
			ajo_set(ctx, request->handle, "result", JS_FALSE) < 0) { goto failed; } }
	request->dns_pending = 1; request->state = AJO_NET_DNS;
	if (ajo_net_arm(request, &request->deadline, ajo_net_expire, request->overall_timeout) < 0) { JS_ThrowInternalError(ctx, "cannot arm request deadline"); goto failed; }
	/* The shared pool starts on first use, so an App that never fetches runs no workers. */
	pool = ajo_pool_shared(request->loop, ctx);
	if (!pool || ajo_pool_submit(pool, ajo_net_resolve, ajo_net_resolved,
		ajo_net_discard, request) < 0) {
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
static int ajo_net_exports(JSContext *ctx, JSModuleDef *module) {
	return JS_SetModuleExport(ctx, module, "request", JS_NewCFunction(ctx, ajo_net_request, "request", 1)); }
JSModuleDef *ajo_net_module_init(JSContext *ctx, const char *name) {
	JSRuntime *runtime = JS_GetRuntime(ctx);
	JS_NewClassID(runtime, &ajo_net_handle_class);
	if (!JS_IsRegisteredClass(runtime, ajo_net_handle_class) &&
		JS_NewClass(runtime, ajo_net_handle_class, &ajo_net_handle_definition) < 0) { return NULL; }
	return JS_NewCModule(ctx, name, ajo_net_exports); }
