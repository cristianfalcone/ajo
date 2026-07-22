#!/bin/sh
set -eu
export LC_ALL=C

fail() {
	printf '[ajo] [error] readiness test: %s\n' "$*" >&2
	exit 1
}

case $0 in
	*/*) test_dir=${0%/*} ;;
	*) test_dir=. ;;
esac
test_dir=$(CDPATH='' cd -- "$test_dir" && pwd -P) || fail 'cannot resolve test directory'

# shellcheck disable=SC1091
. "$test_dir/readiness.sh"

log() { :; }
error() { :; }

test_root=$(mktemp -d /tmp/ajo-server-readiness-test.XXXXXX)
case $test_root in
	/tmp/ajo-server-readiness-test.*) ;;
	*) fail 'unexpected temporary test directory' ;;
esac

cleanup() {
	cleanup_status=$?
	trap - EXIT HUP INT TERM
	set +e
	case $test_root in
		/tmp/ajo-server-readiness-test.*)
			test_suffix=${test_root#/tmp/ajo-server-readiness-test.}
			case $test_suffix in
				''|*/*) [ "$cleanup_status" -ne 0 ] || cleanup_status=1 ;;
				*)
					if ! rm -rf -- "$test_root" 2>/dev/null; then
						printf '[ajo] [error] cannot remove readiness test directory\n' >&2
						[ "$cleanup_status" -ne 0 ] || cleanup_status=1
					fi
					;;
			esac
			;;
		*) [ "$cleanup_status" -ne 0 ] || cleanup_status=1 ;;
	esac
	exit "$cleanup_status"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

fake_bin=$test_root/bin
mkdir "$fake_bin"
attempts=$test_root/attempts
sleeps=$test_root/sleeps
clock=$test_root/clock
url=$test_root/url
timeouts=$test_root/timeouts
ssh_attempts=$test_root/ssh-attempts
ssh_targets=$test_root/ssh-targets

cat > "$fake_bin/wget" <<'EOF'
#!/bin/sh
request_url=
emit_body=false
for argument do
	case $argument in
		http://*) request_url=$argument ;;
		-qO-) emit_body=true ;;
	esac
done
printf '%s\n' "$request_url" >> "$AJO_READINESS_URL"
attempt_count=$(awk 'END { print NR + 0 }' "$AJO_READINESS_ATTEMPTS" 2>/dev/null || printf '0\n')
printf '%s\n' attempt >> "$AJO_READINESS_ATTEMPTS"
if [ "$attempt_count" -ge "${AJO_READINESS_SUCCEED_AFTER:-999}" ]; then
	[ "$emit_body" = false ] || printf 'ajo deployment server\n'
	exit 0
fi
exit 1
EOF
cat > "$fake_bin/date" <<'EOF'
#!/bin/sh
IFS= read -r now < "$AJO_READINESS_CLOCK" || exit 1
tail -n +2 "$AJO_READINESS_CLOCK" > "$AJO_READINESS_CLOCK.next" || exit 1
mv "$AJO_READINESS_CLOCK.next" "$AJO_READINESS_CLOCK" || exit 1
printf '%s\n' "$now"
EOF
cat > "$fake_bin/sleep" <<'EOF'
#!/bin/sh
printf '%s\n' "$1" >> "$AJO_READINESS_SLEEPS"
EOF
cat > "$fake_bin/busybox" <<'EOF'
#!/bin/sh
[ "$1" = timeout ] || exit 2
shift
[ "$1" = -s ] && [ "$2" = KILL ] || exit 2
shift 2
printf '%s\n' "$1" >> "$AJO_READINESS_TIMEOUTS"
shift
"$@"
EOF
cat > "$fake_bin/ssh" <<'EOF'
#!/bin/sh
for argument do
	case $argument in
		ajo@*) printf '%s\n' "$argument" >> "$AJO_READINESS_SSH_TARGETS" ;;
	esac
done
ssh_attempt_count=$(awk 'END { print NR + 0 }' "$AJO_READINESS_SSH_ATTEMPTS" \
	2>/dev/null || printf '0\n')
printf '%s\n' attempt >> "$AJO_READINESS_SSH_ATTEMPTS"
[ "$ssh_attempt_count" -ge "${AJO_READINESS_SSH_SUCCEED_AFTER:-999}" ]
EOF
chmod +x "$fake_bin/wget" "$fake_bin/date" "$fake_bin/sleep" "$fake_bin/busybox" \
	"$fake_bin/ssh"

AJO_READINESS_ATTEMPTS=$attempts
AJO_READINESS_SLEEPS=$sleeps
AJO_READINESS_CLOCK=$clock
AJO_READINESS_URL=$url
AJO_READINESS_TIMEOUTS=$timeouts
AJO_READINESS_SSH_ATTEMPTS=$ssh_attempts
AJO_READINESS_SSH_TARGETS=$ssh_targets
export AJO_READINESS_ATTEMPTS AJO_READINESS_SLEEPS AJO_READINESS_CLOCK
export AJO_READINESS_URL AJO_READINESS_TIMEOUTS
export AJO_READINESS_SSH_ATTEMPTS
export AJO_READINESS_SSH_TARGETS
original_path=$PATH
PATH=$fake_bin:$PATH
export PATH

: > "$attempts"
: > "$sleeps"
: > "$url"
: > "$timeouts"
printf '100\n100\n100\n101\n101\n102\n102\n' > "$clock"
AJO_READINESS_SUCCEED_AFTER=2
export AJO_READINESS_SUCCEED_AFTER
wait_for_http 9090 5 || fail 'eventual HTTP readiness was rejected'
[ "$(wc -l < "$attempts")" -eq 3 ] || fail 'HTTP readiness used the wrong attempt count'
[ "$(wc -l < "$sleeps")" -eq 2 ] || fail 'HTTP readiness used the wrong sleep count'
[ "$(cat "$timeouts")" = '5
4
3' ] || fail 'HTTP readiness did not give each attempt only its remaining budget'
if grep -Fvx 'http://127.0.0.1:9090' "$url" >/dev/null; then
	fail 'HTTP readiness used an unexpected URL'
fi

: > "$attempts"
: > "$url"
: > "$timeouts"
AJO_READINESS_SUCCEED_AFTER=0
export AJO_READINESS_SUCCEED_AFTER
http_body=$(fetch_http_body 9091 4) || fail 'bounded HTTP body fetch was rejected'
[ "$http_body" = 'ajo deployment server' ] || fail 'HTTP body fetch lost response content'
[ "$(cat "$timeouts")" = 4 ] || fail 'HTTP body fetch omitted its outer timeout'
[ "$(cat "$url")" = 'http://127.0.0.1:9091' ] || fail 'HTTP body fetch used an unexpected URL'

: > "$attempts"
: > "$sleeps"
: > "$timeouts"
printf '200\n200\n202\n' > "$clock"
AJO_READINESS_SUCCEED_AFTER=999
export AJO_READINESS_SUCCEED_AFTER
if wait_for_http 8080 2; then
	fail 'HTTP timeout was accepted'
fi
[ "$(wc -l < "$attempts")" -eq 1 ] || fail 'HTTP timeout retried beyond its budget'
[ ! -s "$sleeps" ] || fail 'HTTP timeout slept after exhausting its budget'
[ "$(cat "$timeouts")" = 2 ] || fail 'HTTP timeout did not cap the attempt to its budget'

: > "$attempts"
: > "$sleeps"
: > "$timeouts"
printf '400\n400\n403\n' > "$clock"
AJO_READINESS_SUCCEED_AFTER=0
export AJO_READINESS_SUCCEED_AFTER
if wait_for_http 8080 2; then
	fail 'HTTP success after the deadline was accepted'
fi
[ "$(wc -l < "$attempts")" -eq 1 ] || \
	fail 'late HTTP success used the wrong attempt count'
[ ! -s "$sleeps" ] || fail 'late HTTP success slept after exhausting its budget'
[ "$(cat "$timeouts")" = 2 ] || \
	fail 'late HTTP success did not cap its attempt to the remaining budget'

if wait_for_http bad 1 || wait_for_http 12x 1 || wait_for_http 0 1 || \
	wait_for_http 65536 1 || wait_for_http 8080 bad || \
	wait_for_http 8080 12x || wait_for_http 8080 0 || \
	wait_for_http 8080 3601 || wait_for_http 8080 1 extra || \
	fetch_http_body bad 1 || fetch_http_body 12x 1 || fetch_http_body 0 1 || \
	fetch_http_body 65536 1 || fetch_http_body 8080 bad || \
	fetch_http_body 8080 12x || fetch_http_body 8080 0 || \
	fetch_http_body 8080 3601 || fetch_http_body 8080 1 extra; then
	fail 'invalid HTTP readiness arguments were accepted'
fi

: > "$attempts"
: > "$sleeps"
: > "$timeouts"
printf '500x\n' > "$clock"
if wait_for_http 8080 1; then
	fail 'malformed HTTP clock output was accepted'
fi

test_ssh_private_key_file=$test_root/id_ed25519
: > "$test_ssh_private_key_file"
: > "$ssh_attempts"
: > "$ssh_targets"
: > "$sleeps"
: > "$timeouts"
printf '300\n300\n300\n302\n302\n' > "$clock"
AJO_READINESS_SSH_SUCCEED_AFTER=1
export AJO_READINESS_SSH_SUCCEED_AFTER
wait_for_ssh 2222 5 || fail 'eventual SSH readiness was rejected'
[ "$(wc -l < "$ssh_attempts")" -eq 2 ] || \
	fail 'SSH readiness used the wrong attempt count'
[ "$(cat "$sleeps")" = 2 ] || fail 'SSH readiness used the wrong retry delay'
[ "$(cat "$timeouts")" = '5
3' ] || fail 'SSH readiness did not cap attempts to its remaining budget'
[ "$(sort -u "$ssh_targets")" = 'ajo@127.0.0.1' ] && \
	[ "$(wc -l < "$ssh_targets")" -eq 2 ] || \
	fail 'SSH readiness did not use the IPv4 QEMU loopback target'

if wait_for_ssh bad 1 || wait_for_ssh 12x 1 || wait_for_ssh 0 1 || \
	wait_for_ssh 65536 1 || wait_for_ssh 2222 bad || \
	wait_for_ssh 2222 12x || wait_for_ssh 2222 0 || \
	wait_for_ssh 2222 3601 || wait_for_ssh 2222 1 extra; then
	fail 'invalid SSH readiness arguments were accepted'
fi

: > "$ssh_attempts"
: > "$sleeps"
: > "$timeouts"
printf '600x\n' > "$clock"
if wait_for_ssh 2222 1; then
	fail 'malformed SSH clock output was accepted'
fi

hang_bin=$test_root/hang-bin
mkdir "$hang_bin"
hang_requests=$test_root/hang-requests
: > "$hang_requests"
cat > "$hang_bin/busybox" <<'EOF'
#!/bin/sh
[ "$1" = timeout ] || exit 2
shift
[ "$1" = -s ] && [ "$2" = KILL ] || exit 2
shift 2
timeout_seconds=$1
shift
"$@" &
timeout_pid=$!
(
	sleep "$timeout_seconds"
	kill -KILL "$timeout_pid" 2>/dev/null
) &
watchdog_pid=$!
if wait "$timeout_pid"; then
	timeout_status=0
else
	timeout_status=$?
fi
kill "$watchdog_pid" 2>/dev/null || :
wait "$watchdog_pid" 2>/dev/null || :
exit "$timeout_status"
EOF
cat > "$hang_bin/wget" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$AJO_READINESS_HANG_REQUESTS"
request_count=$(awk 'END { print NR + 0 }' "$AJO_READINESS_HANG_REQUESTS")
[ "$request_count" -gt 1 ] || exit 0
exec sleep 30
EOF
cat > "$hang_bin/ssh" <<'EOF'
#!/bin/sh
exec sleep 30
EOF
chmod +x "$hang_bin/busybox" "$hang_bin/wget" "$hang_bin/ssh"
PATH=$hang_bin:$original_path
export PATH
AJO_READINESS_HANG_REQUESTS=$hang_requests
export AJO_READINESS_HANG_REQUESTS
hang_started=$(date +%s) || fail 'cannot start the hanging readiness clock'
if wait_for_http 8080 1 && fetch_http_body 8080 1; then
	fail 'hanging HTTP body fetch was accepted after readiness'
fi
hang_finished=$(date +%s) || fail 'cannot finish the hanging readiness clock'
hang_elapsed=$((hang_finished - hang_started))
[ "$hang_elapsed" -ge 1 ] || fail 'hanging HTTP body fetch was not exercised'
[ "$hang_elapsed" -le 4 ] || fail 'hanging HTTP body fetch exceeded the real deadline'
[ "$(cat "$hang_requests")" = '-qO /dev/null http://127.0.0.1:8080
-T 1 -qO- http://127.0.0.1:8080' ] || \
	fail 'readiness and body fetch did not use the expected bounded requests'

hang_started=$(date +%s) || fail 'cannot start the hanging SSH readiness clock'
if wait_for_ssh 2222 1; then
	fail 'hanging SSH probe was accepted'
fi
hang_finished=$(date +%s) || fail 'cannot finish the hanging SSH readiness clock'
hang_elapsed=$((hang_finished - hang_started))
[ "$hang_elapsed" -ge 1 ] || fail 'hanging SSH probe was not exercised'
[ "$hang_elapsed" -le 4 ] || fail 'hanging SSH probe exceeded the real deadline'

PATH=$original_path
export PATH
printf '[ajo] readiness tests passed\n'
