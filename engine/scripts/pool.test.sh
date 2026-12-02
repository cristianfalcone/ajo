#!/bin/sh
. "$(dirname -- "$0")/harness.sh"
[ -f "$WORK/build-noparser/libqjs.a" ] || fail 'parserless library missing; run scripts/build.sh all'
cc -std=c11 -O2 -Wall -Wextra -Werror -I "$WORK/src" -I "$REPO/src" \
	"$REPO/tests/pool.c" "$REPO/src/pool.c" "$REPO/src/loop.c" \
	"$WORK/build-noparser/libqjs.a" -lm -lpthread -o "$WORK/pool-test"
"$WORK/pool-test"
# Importing the pool's users starts no worker: the pool starts on first submit.
seal "$TEMP/idle" '' pool/idle.js || fail 'idle fixture compile failed'
"$ENGINE" "$TEMP/idle" > "$TEMP/stdout" 2> "$TEMP/stderr" & PID=$!
wait_line "$TEMP/stdout" 'idle true' "$PID" 'idle app'
equal "$(awk '$1 == "Threads:" { print $2 }' "/proc/$PID/status")" 1 'importing crypto and net started worker threads'
kill -TERM "$PID" || fail 'SIGTERM delivery failed'
if wait "$PID"; then STATUS=0; else STATUS=$?; fi
equal "$STATUS" 0 'idle app exit status'
[ ! -s "$TEMP/stderr" ] || fail 'idle app wrote stderr'
echo '[ajo] lazy pool test passed'
