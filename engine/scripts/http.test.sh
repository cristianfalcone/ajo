#!/bin/sh
. "$(dirname -- "$0")/harness.sh"
present() { [ -n "$1" ] || fail "$2"; }
request() { curl --max-time 5 "$@"; }
# get PATH STATUS BODY LABEL [CURL-ARGS...]: one request whose status and body
# (empty BODY: an empty body) must match; the head lands in $TEMP/head.
get() {
	TARGET=$1 STATUS=$2 EXPECTED_BODY=$3 LABEL=$4
	shift 4
	: > "$TEMP/body"
	CODE=$(request -sS -D "$TEMP/head" -o "$TEMP/body" -w '%{http_code}' "$@" "$URL$TARGET") ||
		{ cat "$ERR" >&2; fail "$LABEL request failed"; }
	equal "$CODE" "$STATUS" "$LABEL status"
	if [ -n "$EXPECTED_BODY" ]; then equal "$(cat "$TEMP/body")" "$EXPECTED_BODY" "$LABEL body"
	else equal "$(wc -c < "$TEMP/body" | tr -d ' ')" 0 "$LABEL body"; fi
}
fd_count() {
	set -- "/proc/$PID/fd/"*
	[ -L "$1" ] || fail 'cannot inspect server fd table'
	printf '%s\n' "$#"
}
vm_hwm() { awk '/^VmHWM:/{print $2}' "/proc/$PID/status"; }
BIG_ROOT="$TEMP/source-static"
cp -R "$REPO/tests/fixtures/http/static" "$BIG_ROOT"
BIG_NAME="stream-$$.bin"
BIG="$BIG_ROOT/$BIG_NAME"
[ ! -e "$BIG" ] || fail 'generated static fixture already exists'
awk 'BEGIN { for (i = 0; i < 196608; i++) printf "%08x0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRS\n", i }' > "$BIG"
BIG_SIZE=$(wc -c < "$BIG" | tr -d ' ')
equal "$BIG_SIZE" 12582912 'generated static fixture size'
ARTIFACT="$TEMP/artifact" OUT="$TEMP/stdout" ERR="$TEMP/stderr"
cp "$REPO/tests/fixtures/http/http.js" "$TEMP/http.js"
cp -R "$BIG_ROOT" "$TEMP/client"
mkdir -p "$TEMP/outside/static"
printf '%s\n' 'inside static swap' > "$TEMP/client/swap.txt"
printf '%s\n' 'outside static secret' > "$TEMP/outside/secret.txt"
descriptor http.js "$BIG_ROOT" '' false client > "$TEMP/descriptor.json"
"$COMPILER" --input "$TEMP/descriptor.json" --output "$ARTIFACT" || fail 'fixture compile failed'
"$ENGINE" "$ARTIFACT" "$TEMP/outside/static" "$BIG_ROOT" > "$OUT" 2> "$ERR" & PID=$!
wait_line "$OUT" listening "$PID" 'server'
grep -qx 'static-confine true' "$OUT" || fail 'static root authority construction checks did not pass'
URL=http://127.0.0.1:8123
get /echo 200 'GET /echo' GET -H 'X-Repeat: one' -H 'X-Repeat: two'
equal "$(grep -ic '^x-method: GET' "$TEMP/head")" 1 'GET method header'
equal "$(grep -ic '^x-target: /echo' "$TEMP/head")" 1 'GET target header'
equal "$(grep -ic '^x-repeat: ' "$TEMP/head")" 2 'GET repeated header'
equal "$(grep -ic '^x-repeat: one' "$TEMP/head")" 1 'GET first repeated value'
equal "$(grep -ic '^x-repeat: two' "$TEMP/head")" 1 'GET second repeated value'
printf 'length-body' > "$TEMP/input"
get /echo 200 length-body Content-Length --data-binary @"$TEMP/input"
printf 'chunk-body' > "$TEMP/input"
get /echo 200 chunk-body chunked -H 'Transfer-Encoding: chunked' --data-binary @"$TEMP/input"
printf 'body-over-sixteen-bytes' > "$TEMP/input"
get /big 413 'Payload Too Large' oversize --data-binary @"$TEMP/input"
equal "$(grep -ic '^connection: close' "$TEMP/head")" 1 'oversize connection close'
get /cookies 200 cookies cookies
equal "$(grep -ic '^set-cookie: ' "$TEMP/head")" 2 'Set-Cookie count'
CODE=$(request -sS -I -D "$TEMP/head" -o /dev/null -w '%{http_code}' "$URL/head-me")
equal "$CODE" 200 'HEAD status'
equal "$(awk 'BEGIN{IGNORECASE=1} /^Content-Length:/{gsub("\r",""); print $2}' "$TEMP/head")" 10 'HEAD length'
request -s -I "$URL/head-me" --next -s "$URL/echo" -o "$TEMP/after-head" > /dev/null || fail 'HEAD keep-alive failed'
equal "$(cat "$TEMP/after-head")" 'GET /echo' 'framing after HEAD (stray body would corrupt it)'
get /nobody204 204 '' 204
if grep -qi '^content-length:' "$TEMP/head"; then fail '204 emitted Content-Length'; fi
get /boom 500 'Internal Server Error' throw
get /out-of-range 500 'Internal Server Error' 'out-of-range handler'
get /detached-body 500 'Internal Server Error' 'detached response body'
grep -F 'ArrayBuffer is detached' "$ERR" > /dev/null || fail 'detached response diagnostic missing'
get /echo 200 'GET /echo' 'after detached response'
get /detached-empty 500 'Internal Server Error' 'detached empty response'
get /byte-view 200 234 'byte view offset and length'
get /empty-bytes 200 '' 'empty byte body'
grep -iq '^content-length: 0' "$TEMP/head" || fail 'empty byte body Content-Length'
get /resized-body 200 AA 'resized byte body'
grep -iq '^content-length: 2' "$TEMP/head" || fail 'resized byte body Content-Length'
get /grown-body 200 ABCD 'grown byte body'
grep -iq '^content-length: 4' "$TEMP/head" || fail 'grown byte body Content-Length'
command -v nc > /dev/null || fail 'nc missing (required for raw request tests)'
printf 'GET /echo HTTP/1.1\r\n\r\n' | nc -w 5 127.0.0.1 8123 > "$TEMP/raw" || fail 'raw no-Host request failed'
head -1 "$TEMP/raw" | grep -q '^HTTP/1.1 400 ' || fail 'request without Host was not refused'
printf 'GET /echo HTTP/1.1\r\nHost: a\r\nHost: b\r\n\r\n' | nc -w 5 127.0.0.1 8123 > "$TEMP/raw" || fail 'raw dual-Host request failed'
head -1 "$TEMP/raw" | grep -q '^HTTP/1.1 400 ' || fail 'request with two Host headers was not refused'
HEADER_CAP=100
# Host and Connection count toward the cap; the rest are filler lines.
headers() { INDEX=3; while [ "$INDEX" -le "$1" ]; do printf 'X-Filler-%s: 1\r\n' "$INDEX"; INDEX=$((INDEX + 1)); done; }
{ printf 'GET /echo HTTP/1.1\r\nHost: a\r\nConnection: close\r\n'; headers "$HEADER_CAP"; printf '\r\n'; } |
	nc -w 5 127.0.0.1 8123 > "$TEMP/raw" || fail 'raw request at the header cap failed'
head -1 "$TEMP/raw" | grep -q '^HTTP/1.1 200 ' || fail 'request at the header cap was not served'
{ printf 'GET /echo HTTP/1.1\r\nHost: a\r\nConnection: close\r\n'; headers $((HEADER_CAP + 1)); printf '\r\n'; } |
	nc -w 5 127.0.0.1 8123 > "$TEMP/raw" || fail 'raw request above the header cap failed'
head -1 "$TEMP/raw" | grep -q '^HTTP/1.1 431 ' || fail 'request above the header cap was not refused with 431'
# answer REQUEST STATUS LABEL: one raw request (printf %b escapes) answered with STATUS.
answer() {
	printf '%b' "$1" | nc -w 5 127.0.0.1 8123 > "$TEMP/raw" || fail "raw $3 request failed"
	head -1 "$TEMP/raw" | grep -q "^HTTP/1.1 $2 " || fail "$3 was not answered with $2"
}
answer 'POST /echo HTTP/1.1\r\nHost: a\r\nContent-Length: 1\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n' 400 'Content-Length with Transfer-Encoding'
answer 'POST /echo HTTP/1.1\r\nHost: a\r\nContent-Length: 1\r\nContent-Length: 1\r\n\r\nx' 400 'duplicate Content-Length'
answer 'POST /echo HTTP/1.1\r\nHost: a\r\nTransfer-Encoding: chunked\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n' 400 'duplicate Transfer-Encoding'
answer 'POST /echo HTTP/1.1\r\nHost: a\r\nTransfer-Encoding: gzip\r\n\r\n' 400 'Transfer-Encoding other than chunked'
answer 'GET /echo HTTP/1.1\r\nHost: a\r\n folded\r\n\r\n' 400 'obs-fold header line'
answer 'GET /echo HTTP/1.1\r\nHost: a\nX: b\r\n\r\n' 400 'bare LF in a header line'
# /big reads its body with a 16-byte limit and answers the body error's status.
CHUNKED='POST /big HTTP/1.1\r\nHost: a\r\nConnection: close\r\nTransfer-Encoding: chunked\r\n\r\n'
answer "${CHUNKED}5;name=value\r\nhello\r\n0\r\nX-Trailer: t\r\n\r\n" 200 'chunk extension and trailer'
equal "$(tail -c 8 "$TEMP/raw")" accepted 'chunk extension and trailer body'
answer "${CHUNKED}5\r\nhelloXX0\r\n\r\n" 400 'chunk data without CRLF'
answer "${CHUNKED};x\r\nX: y\r\n\r\n" 400 'empty chunk size'
answer "${CHUNKED}11\r\n" 413 'chunk size over the body limit'
answer "${CHUNKED}10000000000000000\r\n" 400 'overflowing chunk size'
answer "${CHUNKED}1;$(printf '%8200s' '' | tr ' ' a)\r\na\r\n0\r\n\r\n" 400 'chunk size line over 8 KiB'
answer "${CHUNKED}5\r\nhello\r\n0\r\nnot a field\r\n\r\n" 400 'malformed trailer'
# The app's Transfer-Encoding never reaches the wire: each response carries
# only the host's framing (Content-Length, none, or a close-delimited stream).
framed() {
	printf '%s %s HTTP/1.1\r\nHost: a\r\nConnection: close\r\n\r\n' "$1" "$2" | nc -w 5 127.0.0.1 8123 > "$TEMP/raw" ||
		fail "raw $1 $2 request failed"
	printf '%b' "$3" > "$TEMP/raw-expected"
	[ -s "$TEMP/raw" ] && [ -s "$TEMP/raw-expected" ] || fail "raw $1 $2 response was empty"
	cmp -s "$TEMP/raw-expected" "$TEMP/raw" || fail "$1 $2 response framing deviated"
}
framed GET /chunked 'HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Length: 5\r\n\r\n0\r\n\r\n'
framed HEAD /chunked 'HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Length: 5\r\n\r\n'
framed GET /chunked-204 'HTTP/1.1 204 No Content\r\nConnection: close\r\n\r\n'
framed GET /chunked-304 'HTTP/1.1 304 Not Modified\r\nConnection: close\r\n\r\n'
framed GET /chunked-events 'HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Type: text/event-stream\r\nCache-Control: no-store\r\nX-Accel-Buffering: no\r\n\r\ndata: framed\n\n'
request -sS -N -D "$TEMP/head" -o "$TEMP/body" "$URL/events" || fail 'SSE request failed'
printf 'data: 1\n\ndata: 2\n\ndata: 3\n\n' > "$TEMP/expected"
equal "$(wc -c < "$TEMP/body" | tr -d ' ')" 27 'SSE body length'; cmp -s "$TEMP/body" "$TEMP/expected" || fail 'SSE event body'
equal "$(grep -ic '^content-type: text/event-stream' "$TEMP/head")" 1 'SSE content type'
equal "$(grep -ic '^x-accel-buffering: no' "$TEMP/head")" 1 'SSE proxy buffering header'
equal "$(grep -ic '^connection: close' "$TEMP/head")" 1 'SSE connection close'
if grep -qiE '^(content-length|transfer-encoding):' "$TEMP/head"; then fail 'SSE was not close-delimited'; fi
if request --max-time 1 -sS "$URL/slow-events" -o "$TEMP/body" 2> "$TEMP/slow-error"; then fail 'slow SSE did not time out'; fi
CLOSED=0
for _ in $(seq 1 50); do if grep -qx 'slow-events closed' "$OUT"; then CLOSED=1; break; fi; sleep 0.1; done
equal "$CLOSED" 1 'SSE disconnect did not resolve writer.closed'
get /static/hello.txt 200 'hello static world!' static
equal "$(grep -ic '^content-type: text/plain; charset=utf-8' "$TEMP/head")" 1 'static content type'
ETAG=$(awk 'BEGIN{IGNORECASE=1} /^ETag:/{sub("\r$",""); sub(/^[^:]*: /,""); print}' "$TEMP/head"); MODIFIED=$(awk 'BEGIN{IGNORECASE=1} /^Last-Modified:/{sub("\r$",""); sub(/^[^:]*: /,""); print}' "$TEMP/head")
present "$ETAG" 'static ETag missing'; present "$MODIFIED" 'static Last-Modified missing'
get /static/hello.txt 304 '' If-None-Match -H "If-None-Match: \"miss\", $ETAG"
get /static/hello.txt 304 '' If-Modified-Since -H "If-Modified-Since: $MODIFIED"
get /static/hello.txt 206 hello range -H 'Range: bytes=0-4'
equal "$(grep -ic '^content-range: bytes 0-4/20' "$TEMP/head")" 1 'range Content-Range'
get /static/hello.txt 416 '' 'unsatisfiable range' -H 'Range: bytes=999-'
equal "$(grep -ic '^content-range: bytes \*/20' "$TEMP/head")" 1 '416 Content-Range'
get /static/hello.txt 200 'hello static world!' 'stale If-Range' -H 'If-Range: "stale"' -H 'Range: bytes=0-4'
get /static/hello.txt 206 hello 'current If-Range' -H "If-Range: $ETAG" -H 'Range: bytes=0-4'
get /static/hello.txt 200 'hello static world!' 'If-None-Match precedence' -H 'If-None-Match: "miss"' -H "If-Modified-Since: $MODIFIED"
BASE_HWM=$(vm_hwm); present "$BASE_HWM" 'static stream baseline VmHWM missing'
CODE=$(request -sS -D "$TEMP/big-head" -o "$TEMP/big-body" -w '%{http_code}' "$URL/static/$BIG_NAME")
equal "$CODE" 200 'large static status'
sha256sum "$BIG" > "$TEMP/big-file.sha" || fail 'large static fixture hash failed'
sha256sum "$TEMP/big-body" > "$TEMP/big-body.sha" || fail 'large static body hash failed'
BIG_HASH=$(awk '{print $1}' "$TEMP/big-file.sha"); BODY_HASH=$(awk '{print $1}' "$TEMP/big-body.sha")
equal "$BODY_HASH" "$BIG_HASH" 'large static body hash'
BIG_ETAG=$(awk 'BEGIN{IGNORECASE=1} /^ETag:/{sub("\r$",""); sub(/^[^:]*: /,""); print}' "$TEMP/big-head")
present "$BIG_ETAG" 'large static ETag missing'
AFTER_HWM=$(vm_hwm); present "$AFTER_HWM" 'static stream final VmHWM missing'
case "$BASE_HWM$AFTER_HWM" in *[!0-9]*) fail 'static stream VmHWM is not numeric' ;; esac
[ "$AFTER_HWM" -ge "$BASE_HWM" ] || fail 'static stream VmHWM decreased'
HWM_DELTA=$((AFTER_HWM - BASE_HWM)); [ "$HWM_DELTA" -lt 4096 ] || fail "static stream raised VmHWM by $HWM_DELTA KiB"
if ! dd if="$BIG" of="$TEMP/range-expected" bs=1000 skip=1000 count=1 2> "$TEMP/dd-error"; then fail 'large static range fixture extraction failed'; fi
CODE=$(request -sS -D "$TEMP/head" -H 'Range: bytes=1000000-1000999' -o "$TEMP/body" -w '%{http_code}' "$URL/static/$BIG_NAME")
equal "$CODE" 206 'large static range status'; equal "$(wc -c < "$TEMP/body" | tr -d ' ')" 1000 'large static range length'
cmp -s "$TEMP/body" "$TEMP/range-expected" || fail 'large static range body'
equal "$(grep -ic "^content-range: bytes 1000000-1000999/$BIG_SIZE" "$TEMP/head")" 1 'large static range Content-Range'
tail -c 1000 "$BIG" > "$TEMP/suffix-expected" || fail 'large static suffix fixture extraction failed'
CODE=$(request -sS -D "$TEMP/head" -H 'Range: bytes=-1000' -o "$TEMP/body" -w '%{http_code}' "$URL/static/$BIG_NAME")
equal "$CODE" 206 'large static suffix status'; equal "$(wc -c < "$TEMP/body" | tr -d ' ')" 1000 'large static suffix length'
cmp -s "$TEMP/body" "$TEMP/suffix-expected" || fail 'large static suffix body'
SUFFIX_START=$((BIG_SIZE - 1000)); equal "$(grep -ic "^content-range: bytes $SUFFIX_START-$((BIG_SIZE - 1))/$BIG_SIZE" "$TEMP/head")" 1 'large static suffix Content-Range'
get "/static/$BIG_NAME" 416 '' 'large static unsatisfiable range' -H "Range: bytes=$BIG_SIZE-"
equal "$(grep -ic "^content-range: bytes \*/$BIG_SIZE" "$TEMP/head")" 1 'large static 416 Content-Range'
HEAD_RESULT=$(request -sS -I -D "$TEMP/head" -o /dev/null -w '%{http_code} %{size_download}' "$URL/static/$BIG_NAME")
HEAD_CODE=${HEAD_RESULT%% *}; HEAD_BODY=${HEAD_RESULT#* }
equal "$HEAD_CODE" 200 'large static HEAD status'; equal "$HEAD_BODY" 0 'large static HEAD body'
equal "$(awk 'BEGIN{IGNORECASE=1} /^Content-Length:/{gsub("\r",""); print $2}' "$TEMP/head")" "$BIG_SIZE" 'large static HEAD length'
request -s -I "$URL/static/$BIG_NAME" --next -s "$URL/echo" -o "$TEMP/after-big-head" > /dev/null || fail 'large static HEAD keep-alive failed'
equal "$(cat "$TEMP/after-big-head")" 'GET /echo' 'framing after large static HEAD'
get "/static/$BIG_NAME" 304 '' 'large static If-None-Match' -H "If-None-Match: $BIG_ETAG"
get /echo 200 'GET /echo' 'fd baseline request' -H 'Connection: close'
sleep 0.1
BASE_FDS=$(fd_count); present "$BASE_FDS" 'static stream baseline fd count missing'
curl --max-time 30 --limit-rate 100k -sS -o "$TEMP/slow-big" "$URL/static/$BIG_NAME" > "$TEMP/slow-big-out" 2> "$TEMP/slow-big-error" & SLOW_PID=$!
sleep 0.5
kill -0 "$SLOW_PID" 2>/dev/null || fail 'large static slow client exited before disconnect'
ACTIVE_FDS=$(fd_count); present "$ACTIVE_FDS" 'static stream active fd count missing'
[ "$ACTIVE_FDS" -gt "$BASE_FDS" ] || fail 'large static transfer did not open server fds'
kill "$SLOW_PID" 2>/dev/null || fail 'large static slow client kill failed'
if wait "$SLOW_PID" 2>/dev/null; then fail 'large static slow client exited cleanly after kill'; fi
get /echo 200 'GET /echo' 'request after static disconnect' -H 'Connection: close'
FDS_RECOVERED=0
for _ in $(seq 1 20); do
	CURRENT_FDS=$(fd_count)
	if [ "$CURRENT_FDS" = "$BASE_FDS" ]; then FDS_RECOVERED=1; break; fi
	sleep 0.1
done
equal "$FDS_RECOVERED" 1 'static stream fd count did not return to baseline'
# confined LABEL ARTIFACT: '..' and a symlink planted after startup name real
# files outside the static root, and both stay unreachable.
confined() {
	get /static/../manifest.json 404 'Not Found' "$1 raw traversal" --path-as-is
	get /static/%2e%2e/manifest.json 404 'Not Found' "$1 encoded traversal" --path-as-is
	mv "$2/client/swap.txt" "$2/client/swap-original.txt"
	ln -s "$TEMP/outside/secret.txt" "$2/client/swap.txt"
	get /static/swap.txt 404 'Not Found' "$1 swapped static symlink"
}
confined openat2 "$ARTIFACT"
get /static/blob 200 'plain bytes' 'unknown extension'
equal "$(grep -ic '^content-type: application/octet-stream' "$TEMP/head")" 1 'unknown extension content type'
request -sv "$URL/echo" --next --max-time 5 "$URL/echo" > "$TEMP/reuse-body" 2> "$TEMP/reuse-log" || fail 'keep-alive requests failed'
equal "$(cat "$TEMP/reuse-body")" 'GET /echoGET /echo' 'keep-alive bodies'
equal "$(grep -c '< HTTP/1.1 200' "$TEMP/reuse-log")" 2 'keep-alive statuses'
grep -qiE 're-?using existing.*connection' "$TEMP/reuse-log" || fail 'connection was not reused'
get /__quit 200 bye quit
EXITED=0
for _ in $(seq 1 50); do if ! kill -0 "$PID" 2>/dev/null; then EXITED=1; break; fi; sleep 0.1; done
equal "$EXITED" 1 'server exit timeout'
if ! wait "$PID"; then fail 'server exited nonzero'; fi

# Kernels without openat2 take the realpath fallback, which must keep the
# same boundary. Hashed client assets need a fresh artifact for this boot.
cc -std=c11 -O2 -Wall -Wextra -Werror "$REPO/tests/no-openat2.c" -o "$TEMP/no-openat2" ||
	fail 'openat2 blocker compile failed'
FALLBACK_ARTIFACT="$TEMP/artifact-fallback"
"$COMPILER" --input "$TEMP/descriptor.json" --output "$FALLBACK_ARTIFACT" || fail 'fallback fixture compile failed'
"$TEMP/no-openat2" "$ENGINE" "$FALLBACK_ARTIFACT" "$TEMP/outside/static" "$BIG_ROOT" > "$OUT" 2> "$ERR" & PID=$!
wait_line "$OUT" listening "$PID" 'fallback server'
grep -qx 'static-confine true' "$OUT" || fail 'fallback static root authority checks did not pass'
get /static/hello.txt 200 'hello static world!' 'fallback static'
confined fallback "$FALLBACK_ARTIFACT"
get /__quit 200 bye 'fallback quit'
if ! wait "$PID"; then fail 'fallback server exited nonzero'; fi

# Connection budgets: a second instance with short sweep windows. The idle
# window (400 ms) and request cap (1200 ms) are far from every nc/curl
# deadline (5 s) so the assertions read a state, not a race. The first
# artifact was mutated by the symlink-swap test, so these boots (verified
# fail-closed at load) need a fresh one.
SWEEP_ARTIFACT="$TEMP/artifact-sweep"
"$COMPILER" --input "$TEMP/descriptor.json" --output "$SWEEP_ARTIFACT" || fail 'sweep fixture compile failed'
AJO_HTTP_IDLE_MS=400 AJO_HTTP_REQUEST_MS=1200 \
	"$ENGINE" "$SWEEP_ARTIFACT" "$TEMP/outside/static" "$BIG_ROOT" > "$OUT" 2> "$ERR" & PID=$!
wait_line "$OUT" listening "$PID" 'timeout server'
{ printf 'GET /echo HTTP/1.1\r\nHost: a\r\n'; sleep 2; } | nc -w 5 127.0.0.1 8123 > "$TEMP/raw" || fail 'slowloris connection failed'
head -1 "$TEMP/raw" | grep -q '^HTTP/1.1 408 ' || fail 'trickled header was not refused with 408'
grep -q 'Request Timeout' "$TEMP/raw" || fail '408 body did not name the timeout'
IDLE_BASE_FDS=$(fd_count); present "$IDLE_BASE_FDS" 'idle baseline fd count missing'
{ printf 'GET /echo HTTP/1.1\r\nHost: a\r\nConnection: keep-alive\r\n\r\n'; sleep 3; } | nc -w 5 127.0.0.1 8123 > "$TEMP/raw" &
IDLE_NC=$!
sleep 0.2
IDLE_ACTIVE_FDS=$(fd_count); present "$IDLE_ACTIVE_FDS" 'idle active fd count missing'
[ "$IDLE_ACTIVE_FDS" -gt "$IDLE_BASE_FDS" ] || fail 'idle keep-alive connection did not open a server fd'
IDLE_CLOSED=0
for _ in $(seq 1 20); do
	if [ "$(fd_count)" = "$IDLE_BASE_FDS" ]; then IDLE_CLOSED=1; break; fi
	sleep 0.1
done
equal "$IDLE_CLOSED" 1 'idle keep-alive connection survived past the idle window'
if wait "$IDLE_NC" 2>/dev/null; then :; fi
head -1 "$TEMP/raw" | grep -q '^HTTP/1.1 200 ' || fail 'idle keep-alive request was not answered'
STALL_START=$(date +%s)
if request -sS -o "$TEMP/body" -w '%{http_code}' "$URL/stall" > "$TEMP/code" 2> "$TEMP/stall-error"; then
	fail 'stalled handler connection was not cut'
fi
STALL_ELAPSED=$(( $(date +%s) - STALL_START ))
grep -q 'Empty reply from server' "$TEMP/stall-error" || fail 'stalled handler did not close with an empty reply'
[ "$STALL_ELAPSED" -le 3 ] || fail "stalled handler survived past the request cap (${STALL_ELAPSED}s)"
get /echo 200 'GET /echo' 'request after sweep closures'
kill "$PID" 2>/dev/null || fail 'timeout server kill failed'
if wait "$PID" 2>/dev/null; then :; fi

# Descriptor exhaustion: a third instance under a tight fd limit. Hog
# connections exhaust the table; the reserve descriptor drains the backlog
# (excess client sees an immediate close, not a hang), the warning is
# rate-gated to one per burst, and the server recovers when hogs leave.
sh -c "ulimit -n 48; exec \"$ENGINE\" \"$SWEEP_ARTIFACT\" \"$TEMP/outside/static\" \"$BIG_ROOT\"" > "$OUT" 2> "$ERR" & PID=$!
wait_line "$OUT" listening "$PID" 'emfile server'
HOGS=
INDEX=0
EXHAUSTED=0
while [ "$INDEX" -lt 80 ]; do
	{ printf 'GET /echo HTTP/1.1\r\nHost: a\r\n'; sleep 6; } | nc -w 8 127.0.0.1 8123 > /dev/null 2>&1 &
	HOGS="$HOGS $!"
	INDEX=$((INDEX + 1))
	sleep 0.05
	if grep -q 'file descriptors exhausted' "$ERR"; then
		EXHAUSTED=1
		break
	fi
done
if [ "$EXHAUSTED" = 0 ]; then
	for _ in $(seq 1 20); do
		if grep -q 'file descriptors exhausted' "$ERR"; then EXHAUSTED=1; break; fi
		sleep 0.1
	done
fi
equal "$EXHAUSTED" 1 'server descriptor limit was not reached'
EXCESS_START=$(date +%s)
if printf 'GET /echo HTTP/1.1\r\nHost: a\r\n\r\n' | nc -w 5 127.0.0.1 8123 > "$TEMP/excess" 2>/dev/null; then :; fi
EXCESS_ELAPSED=$(( $(date +%s) - EXCESS_START ))
[ "$EXCESS_ELAPSED" -le 2 ] || fail "connection beyond the fd limit hung (${EXCESS_ELAPSED}s) instead of closing"
equal "$(grep -c 'file descriptors exhausted' "$ERR")" 1 'fd exhaustion warning was not rate-gated to one'
for HOG in $HOGS; do kill "$HOG" 2>/dev/null || true; done
for HOG in $HOGS; do if wait "$HOG" 2>/dev/null; then :; fi; done
RECOVERED=0
for _ in $(seq 1 50); do
	if CODE=$(request -sS -o "$TEMP/body" -w '%{http_code}' "$URL/echo" 2>/dev/null) && [ "$CODE" = 200 ]; then RECOVERED=1; break; fi
	sleep 0.1
done
equal "$RECOVERED" 1 'server did not recover after descriptor exhaustion'
kill "$PID" 2>/dev/null || fail 'emfile server kill failed'
if wait "$PID" 2>/dev/null; then :; fi
echo '[ajo] http PASS'
