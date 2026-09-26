#!/bin/sh
set -eu
LC_ALL=C
REPO=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
WORK=/root/ajo
for TOOL in ajo-engine-compiler ajo-engine; do
	[ -x "$WORK/bin/$TOOL" ] || { echo "[ajo] [error] bin/$TOOL missing" >&2; exit 1; }
done
if [ "${AJO_FETCH_NETNS:-}" != 1 ]; then
	command -v unshare >/dev/null 2>&1 || { echo '[ajo] [error] unshare missing' >&2; exit 1; }
	exec unshare -Urn env AJO_FETCH_NETNS=1 /bin/sh "$0"
fi
command -v ip >/dev/null 2>&1 || { echo '[ajo] [error] ip missing' >&2; exit 1; }
PUBLIC=93.184.216.34
ip link set lo up || { echo '[ajo] [error] cannot enable isolated loopback' >&2; exit 1; }
ip address add "$PUBLIC/32" dev lo || { echo '[ajo] [error] cannot assign isolated public test address' >&2; exit 1; }
TEMP=$(mktemp -d /tmp/ajo-fetch.XXXXXX)
TLS_PID=
CHUNK_PID=
PROXY_PID=
cleanup() {
	for PID in "$TLS_PID" "$CHUNK_PID" "$PROXY_PID"; do
		if [ -n "$PID" ] && kill -0 "$PID" 2>/dev/null; then
			if kill "$PID" 2>/dev/null; then if wait "$PID" 2>/dev/null; then :; fi; fi
		fi
	done
	rm -rf "$TEMP"
}
trap cleanup EXIT HUP INT TERM
fail() { echo "[ajo] [error] $1" >&2; exit 1; }
check() {
	[ -s "$1" ] && [ -s "$2" ] || fail "$4 output was empty"
	cmp -s "$1" "$2" || fail "$4 stdout mismatch"
	[ ! -s "$3" ] || fail "$4 wrote stderr"
}
wait_port() {
	TRIES=0
	while [ "$TRIES" -lt 20 ]; do
		if nc -w 1 "$PUBLIC" "$1" </dev/null >/dev/null 2>&1; then return; fi
		TRIES=$((TRIES + 1)); sleep 0.1
	done
	fail "port $1 did not open"
}
MAIN="$TEMP/main"
"$WORK/bin/ajo-engine-compiler" "$REPO/tests/fixtures/p3/fetch.js" "$MAIN" || fail 'fetch fixture compile failed'
timeout 30 "$WORK/bin/ajo-engine" "$MAIN" > "$TEMP/main.out" 2> "$TEMP/main.err" || {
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
check "$TEMP/main.out" "$TEMP/main.expected" "$TEMP/main.err" 'fetch fixture'

TLS="$TEMP/tls"
mkdir "$TLS"
printf 'trusted tls body\n' > "$TLS/known.txt"
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -sha256 -days 1 \
	-subj "/CN=$PUBLIC" -addext "subjectAltName=IP:$PUBLIC" \
	-keyout "$TLS/key.pem" -out "$TLS/cert.pem" > "$TEMP/openssl.out" 2> "$TEMP/openssl.err" || fail 'certificate generation failed'
(cd "$TLS" && exec openssl s_server -4 -accept "$PUBLIC:18443" -cert cert.pem -key key.pem -quiet -WWW) \
	> "$TEMP/server.out" 2> "$TEMP/server.err" & TLS_PID=$!
wait_port 18443
TRANSPORT="$TEMP/transport"
"$WORK/bin/ajo-engine-compiler" "$REPO/tests/fixtures/p3/fetch.tls.js" "$TRANSPORT" || fail 'transport fixture compile failed'
AJO_CA_FILE="$TLS/cert.pem" timeout 15 "$WORK/bin/ajo-engine" "$TRANSPORT" > "$TEMP/tls.out" 2> "$TEMP/tls.err" || fail 'trusted TLS run failed'
printf 'tls trusted tls body\n' > "$TEMP/tls.expected"
check "$TEMP/tls.out" "$TEMP/tls.expected" "$TEMP/tls.err" 'trusted TLS'
env -u AJO_CA_FILE timeout 15 "$WORK/bin/ajo-engine" "$TRANSPORT" bad-ca > "$TEMP/bad.out" 2> "$TEMP/bad.err" || fail 'untrusted TLS run failed'
printf 'tls-error true\n' > "$TEMP/bad.expected"
check "$TEMP/bad.out" "$TEMP/bad.expected" "$TEMP/bad.err" 'untrusted TLS'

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
timeout 15 "$WORK/bin/ajo-engine" "$TRANSPORT" chunked > "$TEMP/chunk.out" 2> "$TEMP/chunk.err" || fail 'chunked run failed'
printf 'chunked hello world\n' > "$TEMP/chunk.expected"
check "$TEMP/chunk.out" "$TEMP/chunk.expected" "$TEMP/chunk.err" 'chunked response'
timeout 15 "$WORK/bin/ajo-engine" "$TRANSPORT" proxy > "$TEMP/proxy.out" 2> "$TEMP/proxy.err" & PROXY_PID=$!
wait_port 18947
printf 'GET / HTTP/1.1\r\nHost: a\r\n\r\n' | nc -w 5 "$PUBLIC" 18947 > "$TEMP/proxy.raw" || fail 'proxy request failed'
if ! wait "$PROXY_PID"; then fail 'proxy run failed'; fi
PROXY_PID=
printf 'proxy listening\n' > "$TEMP/proxy.expected"
check "$TEMP/proxy.out" "$TEMP/proxy.expected" "$TEMP/proxy.err" 'proxy'
# The upstream's chunked framing is not replayed onto the unchunked body.
printf 'HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Length: 11\r\n\r\nhello world' > "$TEMP/proxy.raw-expected"
[ -s "$TEMP/proxy.raw" ] || fail 'proxy response was empty'
cmp -s "$TEMP/proxy.raw-expected" "$TEMP/proxy.raw" || fail 'proxy response framing deviated'
if ! wait "$CHUNK_PID"; then fail 'chunked server failed'; fi
CHUNK_PID=
echo '[ajo] fetch tests passed'
