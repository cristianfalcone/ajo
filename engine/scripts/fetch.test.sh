#!/bin/sh
. "$(dirname -- "$0")/harness.sh"
# The suite assigns a public address to loopback, so it runs only in the
# network namespace scripts/builder.sh run creates.
[ "${AJO_FETCH_NETNS:-}" = 1 ] || fail 'run inside scripts/builder.sh run'
command -v ip >/dev/null 2>&1 || fail 'ip missing'
PUBLIC=93.184.216.34
ip link set lo up || fail 'cannot enable isolated loopback'
ip address add "$PUBLIC/32" dev lo || fail 'cannot assign isolated public test address'
wait_port() {
	TRIES=0
	while [ "$TRIES" -lt 20 ]; do
		if nc -w 1 "$PUBLIC" "$1" </dev/null >/dev/null 2>&1; then return; fi
		TRIES=$((TRIES + 1)); sleep 0.1
	done
	fail "port $1 did not open"
}
MAIN="$TEMP/main"
seal "$MAIN" runtime:net fetch/fetch.js || fail 'fetch fixture compile failed'
timeout 30 "$ENGINE" "$MAIN" > "$TEMP/main.out" 2> "$TEMP/main.err" || {
	cat "$TEMP/main.err" >&2
	fail 'fetch fixture run failed'
}
printf '%s\n' \
	'1 true true true true' \
	'2 true' \
	'3 true true true' \
	'4 true true true' \
	'5 true true true' \
	'6 true true' \
	'7 true true true' \
	'8 true' \
	'9 true' \
	'10 true' \
	'11 true true' \
	'12 true true true' \
	'13 true true' \
	'14 true true true' \
	'15 true true' \
	'16 true true' \
	'17 true true' \
	'18 true true' \
	'19 true true' \
	'20 true true true' \
	'21 true' \
	'22 true true' \
	'23 true' \
	'24 true true' \
	'25 true true true true' > "$TEMP/main.expected"
expect_output "$TEMP/main.expected" "$TEMP/main.out" "$TEMP/main.err" 'fetch fixture'

STREAM="$TEMP/stream"
seal "$STREAM" runtime:net fetch/stream.js || fail 'stream fixture compile failed'
timeout 20 "$ENGINE" "$STREAM" > "$TEMP/stream.out" 2> "$TEMP/stream.err" & STREAM_PID=$!
wait_line "$TEMP/stream.out" 'reader paused' "$STREAM_PID" 'stream fixture'
# Only the SSE connection remains established. Its second byte was sent after
# the first read. It must still be in the client's kernel receive queue.
STREAM_PORT=$(printf '%04X' 18931)
queued() {
	awk -v port="$STREAM_PORT" '$3 ~ (":" port "$") && $4 == "01" {
		split($5, q, ":"); print q[2]
	}' /proc/net/tcp
}
for _ in $(seq 1 50); do
	QUEUE=$(queued)
	if [ "$QUEUE" = 00000001 ]; then break; fi
	sleep 0.1
done
equal "$QUEUE" 00000001 'second SSE byte never reached the paused socket'
# A fresh round trip gives the reactor a turn with the byte already readable.
curl -fsS --max-time 5 "http://$PUBLIC:18931/barrier" > /dev/null || fail 'stream barrier failed'
QUEUE=$(queued)
equal "$QUEUE" 00000001 'idle stream consumed the socket or the SSE connection is missing'
curl -fsS --max-time 5 "http://$PUBLIC:18931/resume" > "$TEMP/resumed" || fail 'cannot resume stream reader'
if ! wait "$STREAM_PID"; then cat "$TEMP/stream.err" >&2; fail 'stream fixture run failed'; fi
printf '%s\n' 'reader paused' 'stream passed' > "$TEMP/stream.expected"
expect_output "$TEMP/stream.expected" "$TEMP/stream.out" "$TEMP/stream.err" 'stream fixture'

TLS="$TEMP/tls"
mkdir "$TLS"
printf 'trusted tls body\n' > "$TLS/known.txt"
# More than one input buffer, with every byte value and a varying suffix.
awk 'BEGIN { for (i = 0; i < 256; i++) for (j = 0; j < 256; j++) printf "%c%c", i, j }' > "$TLS/stream.bin"
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -sha256 -days 1 \
	-subj "/CN=$PUBLIC" -addext "subjectAltName=IP:$PUBLIC" \
	-keyout "$TLS/key.pem" -out "$TLS/cert.pem" > "$TEMP/openssl.out" 2> "$TEMP/openssl.err" || fail 'certificate generation failed'
(cd "$TLS" && exec openssl s_server -4 -accept "$PUBLIC:18443" -cert cert.pem -key key.pem -quiet -WWW) \
	> "$TEMP/server.out" 2> "$TEMP/server.err" &
wait_port 18443
TRANSPORT="$TEMP/transport"
seal "$TRANSPORT" runtime:net fetch/transport.js || fail 'transport fixture compile failed'
AJO_CA_FILE="$TLS/cert.pem" timeout 15 "$ENGINE" "$TRANSPORT" > "$TEMP/tls.out" 2> "$TEMP/tls.err" || fail 'trusted TLS run failed'
printf 'tls trusted tls body\n' > "$TEMP/tls.expected"
expect_output "$TEMP/tls.expected" "$TEMP/tls.out" "$TEMP/tls.err" 'trusted TLS'
AJO_CA_FILE="$TLS/cert.pem" timeout 15 "$ENGINE" "$TRANSPORT" tls-stream > "$TEMP/tls-stream.out" 2> "$TEMP/tls-stream.err" || fail 'stream TLS run failed'
od -An -v -tx1 "$TLS/stream.bin" > "$TEMP/tls.hex" || fail 'cannot encode TLS reference bytes'
{ printf 'bytes '; tr -d ' \n' < "$TEMP/tls.hex"; printf '\n'; } > "$TEMP/tls-stream.expected"
expect_output "$TEMP/tls-stream.expected" "$TEMP/tls-stream.out" "$TEMP/tls-stream.err" 'stream TLS bytes'
env -u AJO_CA_FILE timeout 15 "$ENGINE" "$TRANSPORT" bad-ca > "$TEMP/bad.out" 2> "$TEMP/bad.err" || fail 'untrusted TLS run failed'
printf 'tls-error true\n' > "$TEMP/bad.expected"
expect_output "$TEMP/bad.expected" "$TEMP/bad.out" "$TEMP/bad.err" 'untrusted TLS'

# The first 4683 body bytes fit in the 32 KiB input buffer, leaving 7 decrypted bytes in mbedTLS.
awk -v expected="$TEMP/retained.expected" 'BEGIN {
	printf "HTTP/1.1 200 OK\nContent-Length: 4690\n"
	for (i = 0; i < 7000; i++) pad = pad "a"
	for (i = 0; i < 4; i++) printf "X-Pad-%d: %s\n", i, pad
	printf "\n"
	for (i = 0; i < 4690; i++) body = body (i % 10)
	printf "%s", body
	print "retained 4683 7 " body > expected
}' > "$TEMP/retained.response" || fail 'cannot generate retained TLS response'
mkfifo "$TEMP/retained.stdin" || fail 'cannot create retained TLS input pipe'
{ cat "$TEMP/retained.response" || fail 'cannot feed retained TLS response'; exec sleep 10; } > "$TEMP/retained.stdin" &
openssl s_server -4 -accept "$PUBLIC:18444" -cert "$TLS/cert.pem" -key "$TLS/key.pem" -quiet -crlf \
	< "$TEMP/retained.stdin" > "$TEMP/retained.server.out" 2> "$TEMP/retained.server.err" &
for _ in $(seq 1 50); do
	LISTENING=$(awk '$2 ~ /:480C$/ && $4 == "0A" { print $4; exit }' /proc/net/tcp) || fail 'cannot read TCP listeners'
	if [ "$LISTENING" = 0A ]; then break; fi
	sleep 0.1
done
equal "$LISTENING" 0A 'retained TLS server did not listen on port 18444'
AJO_CA_FILE="$TLS/cert.pem" timeout 15 "$ENGINE" "$TRANSPORT" tls-retained > "$TEMP/retained.out" 2> "$TEMP/retained.err" || fail 'retained TLS run failed'
(expect_output "$TEMP/retained.expected" "$TEMP/retained.out" "$TEMP/retained.err" 'retained TLS') || {
	cat "$TEMP/retained.out" "$TEMP/retained.err" >&2
	exit 1
}

if nc -h 2>&1 | grep -q -- '-p PORT'; then NC_PORT=1; else NC_PORT=0; fi
# upstream RESPONSE CONNECTIONS: serve RESPONSE (printf %b escapes) on port
# 18946 to CONNECTIONS connections in turn, the first being wait_port's probe.
upstream() {
	printf '%b' "$1" > "$TEMP/chunk.response"
	(
		for _ in $(seq 1 "$2"); do
			if [ "$NC_PORT" -eq 1 ]; then nc -l -p 18946 < "$TEMP/chunk.response"
			else nc -N -l 18946 < "$TEMP/chunk.response"
			fi
		done
	) > "$TEMP/chunk.server.out" 2> "$TEMP/chunk.server.err" & CHUNK_PID=$!
	wait_port 18946
	sleep 0.1
}
upstream 'HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n6\r\nhello \r\n5\r\nworld\r\n0\r\n\r\n' 3
timeout 15 "$ENGINE" "$TRANSPORT" chunked > "$TEMP/chunk.out" 2> "$TEMP/chunk.err" || fail 'chunked run failed'
printf 'chunked hello world\n' > "$TEMP/chunk.expected"
expect_output "$TEMP/chunk.expected" "$TEMP/chunk.out" "$TEMP/chunk.err" 'chunked response'
timeout 15 "$ENGINE" "$TRANSPORT" proxy > "$TEMP/proxy.out" 2> "$TEMP/proxy.err" & PROXY_PID=$!
wait_port 18947
printf 'GET / HTTP/1.1\r\nHost: a\r\n\r\n' | nc -w 5 "$PUBLIC" 18947 > "$TEMP/proxy.raw" || fail 'proxy request failed'
if ! wait "$PROXY_PID"; then fail 'proxy run failed'; fi
printf 'proxy listening\n' > "$TEMP/proxy.expected"
expect_output "$TEMP/proxy.expected" "$TEMP/proxy.out" "$TEMP/proxy.err" 'proxy'
# The upstream's chunked framing is not replayed onto the unchunked body.
printf 'HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Length: 11\r\n\r\nhello world' > "$TEMP/proxy.raw-expected"
[ -s "$TEMP/proxy.raw" ] || fail 'proxy response was empty'
cmp -s "$TEMP/proxy.raw-expected" "$TEMP/proxy.raw" || fail 'proxy response framing deviated'
if ! wait "$CHUNK_PID"; then fail 'chunked server failed'; fi
# framing RESPONSE EXPECTED LABEL: one fetch (maxBody 16) of RESPONSE prints
# its body or its error code.
check_frame() {
	upstream "$1" 2
	timeout 15 "$ENGINE" "$TRANSPORT" "$4" > "$TEMP/chunk.out" 2> "$TEMP/chunk.err" || fail "$3 run failed"
	printf '%s\n' "$2" > "$TEMP/chunk.expected"
	expect_output "$TEMP/chunk.expected" "$TEMP/chunk.out" "$TEMP/chunk.err" "$3"
}
framing() {
	check_frame "$1" "chunked $2" "$3" chunked
	if wait "$CHUNK_PID"; then :; fi
}
CHUNKED='HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n'
framing "${CHUNKED}5;name=value\r\nhello\r\n0\r\nX-Trailer: t\r\n\r\n" hello 'chunk extension and trailer'
framing "${CHUNKED}5\r\nhelloXX0\r\n\r\n" EPROTO 'chunk data without CRLF'
framing "${CHUNKED};x\r\nX: y\r\n\r\n" EPROTO 'empty chunk size'
framing "${CHUNKED}10000000000000000\r\n" EPROTO 'overflowing chunk size'
framing "${CHUNKED}11\r\n" EBODYLIMIT 'chunk size over maxBody'
framing "${CHUNKED}5\r\nhello\r\n0\r\nnot a field\r\n\r\n" EPROTO 'malformed trailer'
framing 'HTTP/1.1 200 OK\r\nContent-Length: 1\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n' EPROTO 'Content-Length with Transfer-Encoding'
framing 'HTTP/1.1 200 OK\r\nContent-Length: 1\r\nContent-Length: 1\r\n\r\nx' EPROTO 'duplicate Content-Length'
framing 'HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n' EPROTO 'duplicate Transfer-Encoding'
framing 'HTTP/1.1 200 OK\r\nTransfer-Encoding: gzip\r\n\r\n0\r\n\r\n' EPROTO 'Transfer-Encoding other than chunked'
framing 'HTTP/1.1 200 OK\r\nContent-Length: 1\r\n folded\r\n\r\nx' EPROTO 'obs-fold header line'
framing 'HTTP/1.1 200 OK\r\nContent-Length: 1\r\nX: a\nY: b\r\n\r\nx' EPROTO 'bare LF in a header line'
stream_framing() {
	check_frame "$1" "$2" "$3" "${4:-stream}"
	wait "$CHUNK_PID" || fail "$3 upstream failed"
}
HEAD='HTTP/1.1 200 OK\r\n'
BYTES='a\0000\0377'
stream_framing "${HEAD}Content-Length: 3\r\n\r\n${BYTES}" 'bytes 6100ff' 'stream Content-Length'
stream_framing "${HEAD}\r\n${BYTES}" 'bytes 6100ff' 'stream EOF'
stream_framing "${CHUNKED}1;name=value\r\na\r\n2\r\n\0000\0377\r\n0\r\nX-Trailer: t\r\n\r\n" 'bytes 6100ff' 'stream chunked'
stream_framing "${CHUNKED}1\r\naXX" 'body-error 61 TypeError EPROTO malformed chunked response true' 'stream malformed after data'
stream_framing "${HEAD}Content-Length: 2\r\n\r\na" 'body-error 61 TypeError EPROTO truncated HTTP response true' 'stream truncated after data'
stream_framing "${CHUNKED}1\r\na\r\n10\r\n" 'body-error 61 TypeError EBODYLIMIT response body limit exceeded true' 'stream cumulative chunk size'
stream_framing "${HEAD}Content-Length: 17\r\n\r\n" 'fetch-error TypeError EBODYLIMIT response body limit exceeded' 'stream declared length over limit'
stream_framing "${CHUNKED}3\r\nab\0303\r\n1\r\n\0261\r\n1\r\nc\r\n0\r\n\r\n" 'text abñc' 'drain split UTF-8' stream-text
echo '[ajo] fetch tests passed'
