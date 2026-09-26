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
"$COMPILER" "$REPO/tests/fixtures/fetch/fetch.js" "$MAIN" || fail 'fetch fixture compile failed'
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
"$COMPILER" "$REPO/tests/fixtures/fetch/transport.js" "$TRANSPORT" || fail 'transport fixture compile failed'
AJO_CA_FILE="$TLS/cert.pem" timeout 15 "$ENGINE" "$TRANSPORT" > "$TEMP/tls.out" 2> "$TEMP/tls.err" || fail 'trusted TLS run failed'
printf 'tls trusted tls body\n' > "$TEMP/tls.expected"
expect_output "$TEMP/tls.expected" "$TEMP/tls.out" "$TEMP/tls.err" 'trusted TLS'
env -u AJO_CA_FILE timeout 15 "$ENGINE" "$TRANSPORT" bad-ca > "$TEMP/bad.out" 2> "$TEMP/bad.err" || fail 'untrusted TLS run failed'
printf 'tls-error true\n' > "$TEMP/bad.expected"
expect_output "$TEMP/bad.expected" "$TEMP/bad.out" "$TEMP/bad.err" 'untrusted TLS'

printf 'HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n6\r\nhello \r\n5\r\nworld\r\n0\r\n\r\n' > "$TEMP/chunk.response"
if nc -h 2>&1 | grep -q -- '-p PORT'; then NC_PORT=1; else NC_PORT=0; fi
(
	for _ in 1 2 3; do
		if [ "$NC_PORT" -eq 1 ]; then nc -l -p 18946 < "$TEMP/chunk.response"
		else nc -l 18946 < "$TEMP/chunk.response"
		fi
	done
) > "$TEMP/chunk.server.out" 2> "$TEMP/chunk.server.err" & CHUNK_PID=$!
wait_port 18946
sleep 0.1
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
echo '[ajo] fetch tests passed'
