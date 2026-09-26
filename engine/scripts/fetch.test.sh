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

TLS="$TEMP/tls"
mkdir "$TLS"
printf 'trusted tls body\n' > "$TLS/known.txt"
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
env -u AJO_CA_FILE timeout 15 "$ENGINE" "$TRANSPORT" bad-ca > "$TEMP/bad.out" 2> "$TEMP/bad.err" || fail 'untrusted TLS run failed'
printf 'tls-error true\n' > "$TEMP/bad.expected"
expect_output "$TEMP/bad.expected" "$TEMP/bad.out" "$TEMP/bad.err" 'untrusted TLS'

if nc -h 2>&1 | grep -q -- '-p PORT'; then NC_PORT=1; else NC_PORT=0; fi
# upstream RESPONSE CONNECTIONS: serve RESPONSE (printf %b escapes) on port
# 18946 to CONNECTIONS connections in turn, the first being wait_port's probe.
upstream() {
	printf '%b' "$1" > "$TEMP/chunk.response"
	(
		for _ in $(seq 1 "$2"); do
			if [ "$NC_PORT" -eq 1 ]; then nc -l -p 18946 < "$TEMP/chunk.response"
			else nc -l 18946 < "$TEMP/chunk.response"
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
framing() {
	upstream "$1" 2
	timeout 15 "$ENGINE" "$TRANSPORT" chunked > "$TEMP/chunk.out" 2> "$TEMP/chunk.err" || fail "$3 run failed"
	printf 'chunked %s\n' "$2" > "$TEMP/chunk.expected"
	expect_output "$TEMP/chunk.expected" "$TEMP/chunk.out" "$TEMP/chunk.err" "$3"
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
echo '[ajo] fetch tests passed'
