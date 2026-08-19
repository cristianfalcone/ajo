#!/bin/sh
set -eu
set -f
LC_ALL=C
export LC_ALL

ENGINE=${AJO_ENGINE:-/root/ajo/bin/ajo-engine}
ADMIN_ARTIFACT=/root/ajo/admin-artifact
SESSION_ARTIFACT=/root/ajo/admin-session-artifact
SCRIPT_DIR=$(CDPATH='' cd "$(dirname "$0")" && pwd)
FIXTURES=$SCRIPT_DIR/fixtures
PORT_NUMBER=18080
BASE=http://127.0.0.1:$PORT_NUMBER
APP_SECRET='engine function harness test only secret'
TMP=
SERVER_PID=
FAKE_PID=
SSE_PID=
WORLD_CREATED=0
FAILURES=0

stop_process() {
	stop_pid=$1
	[ -n "$stop_pid" ] || return 0
	kill -0 "$stop_pid" 2>/dev/null || { wait "$stop_pid" 2>/dev/null || :; return 0; }
	kill "$stop_pid" 2>/dev/null || :
	stop_count=0
	while kill -0 "$stop_pid" 2>/dev/null && [ "$stop_count" -lt 100 ]; do
		stop_count=$((stop_count + 1))
		sleep 0.05
	done
	if kill -0 "$stop_pid" 2>/dev/null; then kill -9 "$stop_pid" 2>/dev/null || :; fi
	wait "$stop_pid" 2>/dev/null || :
}

# Invoked by the trap below; SC2329 cannot see through a trap.
# shellcheck disable=SC2329
cleanup() {
	cleanup_status=$?
	trap - 0 1 2 15
	set +e
	stop_process "$SSE_PID"
	stop_process "$SERVER_PID"
	stop_process "$FAKE_PID"
	if [ "$WORLD_CREATED" -eq 1 ]; then
		rm -f /ajo/ops/requests
		rm -f /ajo/data/admin.sqlite /ajo/data/admin.sqlite-wal /ajo/data/admin.sqlite-shm
		rm -f /ajo/data/mail.json /ajo/data/backup-receipt.tsv
		rm -f /ajo/state/host.tsv
		rm -rf /ajo/state/apps /ajo/state/ops /ajo/state/data /ajo/state/images
		rm -rf /ajo/state/ports /ajo/state/certs /ajo/state/security /ajo/state/previews
		rm -rf /ajo/logs/seeded-app /ajo/logs/stopped-app
		rmdir /ajo/data /ajo/logs /ajo/ops /ajo/state /ajo 2>/dev/null || :
	fi
	if [ -n "$TMP" ] && [ -d "$TMP" ]; then rm -rf "$TMP"; fi
	exit "$cleanup_status"
}

trap cleanup 0
trap 'exit 129' 1
trap 'exit 130' 2
trap 'exit 143' 15

pass() { printf 'PASS %s\n' "$1"; }

fail_assert() {
	printf 'FAIL %s\n' "$1"
	FAILURES=$((FAILURES + 1))
}

fatal() {
	printf 'FAIL %s\n' "$1"
	if [ "$#" -gt 1 ]; then printf '%s\n' "$2" >&2; fi
	exit 1
}

normalize_headers() {
	tr '[:upper:]' '[:lower:]' < "$1" | tr -d '\r' > "$2"
}

security_headers() {
	security_label=$1
	security_file=$2
	if grep -Fx 'x-content-type-options: nosniff' "$security_file" >/dev/null 2>&1 &&
		grep -Fx 'referrer-policy: strict-origin-when-cross-origin' "$security_file" >/dev/null 2>&1 &&
		grep -Fx 'permissions-policy: camera=(), microphone=(), geolocation=(), payment=(), usb=()' "$security_file" >/dev/null 2>&1 &&
		grep -Fx "content-security-policy: frame-ancestors 'none'" "$security_file" >/dev/null 2>&1 &&
		! grep -F 'strict-transport-security:' "$security_file" >/dev/null 2>&1; then
		pass "$security_label"
	else
		fail_assert "$security_label"
	fi
}

poll_contains() {
	poll_file=$1
	poll_text=$2
	poll_count=0
	while [ "$poll_count" -lt 200 ]; do
		if [ -f "$poll_file" ] && grep -F "$poll_text" "$poll_file" >/dev/null 2>&1; then return 0; fi
		poll_count=$((poll_count + 1))
		sleep 0.05
	done
	return 1
}

poll_exists() {
	poll_file=$1
	poll_count=0
	while [ "$poll_count" -lt 200 ]; do
		if [ -e "$poll_file" ]; then return 0; fi
		poll_count=$((poll_count + 1))
		sleep 0.05
	done
	return 1
}

poll_equal() {
	poll_left=$1
	poll_right=$2
	poll_count=0
	while [ "$poll_count" -lt 200 ]; do
		if [ -s "$poll_left" ] && cmp -s "$poll_left" "$poll_right"; then return 0; fi
		poll_count=$((poll_count + 1))
		sleep 0.05
	done
	return 1
}

rss_kib() {
	awk '$1 == "VmRSS:" { print $2; found = 1; exit } END { if (!found) exit 1 }' "/proc/$SERVER_PID/status"
}

report_contract() {
	printf '%s\n' \
		'REPORT harness files:' \
		'  packages/admin/tests/engine/function.sh' \
		'  packages/admin/tests/engine/auth-session.js' \
		'  packages/admin/tests/engine/fixtures/host.tsv' \
		'  packages/admin/tests/engine/fixtures/apps.initial.tsv.in' \
		'  packages/admin/tests/engine/fixtures/apps.updated.tsv.in' \
		'  packages/admin/tests/engine/fixtures/images.tsv.in' \
		'  packages/admin/tests/engine/fixtures/ports.tsv.in' \
		'  packages/admin/tests/engine/fixtures/certs.tsv.in' \
		'  packages/admin/tests/engine/fixtures/security.tsv.in' \
		'  packages/admin/tests/engine/fixtures/previews.tsv.in' \
		'  packages/admin/tests/engine/fixtures/data.tsv.in' \
		'  packages/admin/tests/engine/fixtures/ops-result.tsv.in' \
		'  packages/admin/tests/engine/fixtures/backup-receipt.tsv.in' \
		'  packages/admin/tests/engine/fixtures/seeded-app.log' \
		'  packages/admin/tests/engine/fixtures/stopped-app.log' \
		'REPORT auth approach:' \
		'  Direct session insertion through the separately sealed auth-session.js ajo artifact.' \
		'  Evidence: claim is a two-action WebAuthn ceremony; its SSR says there is no password,' \
		'  and verify requires the navigator.credentials.create attestation that wget/curl cannot produce.' \
		'  The helper uses runtime:sqlite plus runtime:crypto SHA-256 and the migrated Owner role/session schema;' \
		'  it does not depend on the sqlite3 CLI, which is not in the ajo-builder package set.' \
		'REPORT exact assertion list:' \
		'  01 nine valid projection fixtures, two per-App logs, FIFO, and fake reader are present' \
		'  02 engine boot/listen and exactly one bootstrap Owner claim URL' \
		'  03 pre-flow engine VmRSS is numeric' \
		'  04 anonymous private route redirects to /login' \
		'  05 /login SSR and WebAuthn-only /claim SSR render' \
		'  06 dynamic public responses carry the exact security-header policy' \
		'  07 both generated JS and CSS assets return their MIME types and security headers' \
		'  08 the sealed helper creates an authenticated Owner session' \
		'  09 dashboard SSR contains seeded host, App, image/status, port-derived URL, and alert projections' \
		'  10 dashboard JSON contains real /proc memory/load/uptime/cpu data and the initial ops-result projection' \
		'  11 per-App SSR renders its seeded overview and JSON contains the seeded 64-KiB-window log tail, data, image, and port' \
		'  12 restart action returns a 16-hex request id' \
		'  13 FIFO capture equals exactly ajo.ops.request/v1 TAB id TAB restart TAB seeded-app' \
		'  14 fake agent publishes the matching plausible ops result projection' \
		'  15 mail channel action succeeds without returning its key' \
		'  16 mail.json is fully published, mode 0600, with no atomic temp file left' \
		'  17 authenticated SSE opens with stream and security headers' \
		'  18 atomic apps projection rename produces an SSE payload containing SSE-WATCH-UPDATE' \
		'  19 post-flow engine VmRSS is numeric and before/after values are reported' \
		'REPORT admin/port bugs found and fixed:' \
		'  None. No admin source file is modified by this harness.' \
		'REPORT exact orchestrator command (PowerShell, one foreground WSL lifetime):' \
		"  wsl.exe -d ajo-builder -- sh -lc 'set -eu; rm -rf /root/ajo/admin-artifact /root/ajo/admin-session-artifact; /root/ajo/bin/ajo-engine-compiler --input /work/ajo-server/packages/admin/.ajo/compiler.json --output /root/ajo/admin-artifact; /root/ajo/bin/ajo-engine-compiler /work/ajo-server/packages/admin/tests/engine/auth-session.js /root/ajo/admin-session-artifact; exec sh /work/ajo-server/packages/admin/tests/engine/function.sh'"
}

report_contract

[ -x "$ENGINE" ] || fatal 'engine executable exists' "$ENGINE is missing or not executable"
[ -f "$ADMIN_ARTIFACT/manifest.json" ] || fatal 'sealed admin artifact exists' "$ADMIN_ARTIFACT/manifest.json is missing"
[ -f "$SESSION_ARTIFACT/manifest.json" ] || fatal 'sealed auth helper artifact exists' "$SESSION_ARTIFACT/manifest.json is missing"
command -v curl >/dev/null 2>&1 || fatal 'curl is available' 'ajo-builder must retain its curl build dependency'

TMP=$(mktemp -d /tmp/ajo-admin-engine-function.XXXXXX)
umask 077

if curl --max-time 0.2 -sS -o /dev/null "$BASE/login" 2>/dev/null; then
	fatal 'harness port is unused before boot' "$BASE already answers"
fi

for world_path in /ajo /ajo/data /ajo/logs /ajo/ops /ajo/state; do
	if [ -L "$world_path" ]; then fatal 'the /ajo world contains no symlinked roots' "$world_path is a symlink"; fi
	if [ -e "$world_path" ] && [ ! -d "$world_path" ]; then
		fatal 'the /ajo world roots are directories' "$world_path is not a directory"
	fi
done

WORLD_CREATED=1
rm -f /ajo/ops/requests
rm -f /ajo/data/admin.sqlite /ajo/data/admin.sqlite-wal /ajo/data/admin.sqlite-shm
rm -f /ajo/data/mail.json /ajo/data/backup-receipt.tsv
rm -f /ajo/state/host.tsv
rm -rf /ajo/state/apps /ajo/state/ops /ajo/state/data /ajo/state/images
rm -rf /ajo/state/ports /ajo/state/certs /ajo/state/security /ajo/state/previews
rm -rf /ajo/logs/seeded-app /ajo/logs/stopped-app
mkdir -p /ajo/data /ajo/ops
mkdir -p /ajo/logs/seeded-app /ajo/logs/stopped-app
mkdir -p /ajo/state/apps /ajo/state/ops /ajo/state/data /ajo/state/images
mkdir -p /ajo/state/ports /ajo/state/certs /ajo/state/security /ajo/state/previews

NOW=$(date +%s)
case "$NOW" in ''|*[!0-9]*) fatal 'current epoch is numeric' ;; esac
UPDATED=$((NOW + 1))
PREVIEW_DEPLOYED=$((NOW - 561600))
PREVIEW_EXPIRES=$((NOW + 43200))

render_fixture() {
	sed \
		-e "s/__NOW__/$NOW/g" \
		-e "s/__UPDATED__/$UPDATED/g" \
		-e "s/__PREVIEW_DEPLOYED__/$PREVIEW_DEPLOYED/g" \
		-e "s/__PREVIEW_EXPIRES__/$PREVIEW_EXPIRES/g" \
		"$FIXTURES/$1" > "$2"
}

render_fixture host.tsv /ajo/state/host.tsv
render_fixture apps.initial.tsv.in /ajo/state/apps/apps.tsv
render_fixture images.tsv.in /ajo/state/images/images.tsv
render_fixture ports.tsv.in /ajo/state/ports/ports.tsv
render_fixture certs.tsv.in /ajo/state/certs/certs.tsv
render_fixture security.tsv.in /ajo/state/security/security.tsv
render_fixture previews.tsv.in /ajo/state/previews/previews.tsv
render_fixture data.tsv.in /ajo/state/data/data.tsv
render_fixture ops-result.tsv.in /ajo/state/ops/last.tsv
render_fixture backup-receipt.tsv.in /ajo/data/backup-receipt.tsv
cp "$FIXTURES/seeded-app.log" /ajo/logs/seeded-app/ctr.log
cp "$FIXTURES/stopped-app.log" /ajo/logs/stopped-app/ctr.log
mkfifo /ajo/ops/requests

PROJECTION_COUNT=0
for projection in \
	/ajo/state/host.tsv \
	/ajo/state/apps/apps.tsv \
	/ajo/state/ops/last.tsv \
	/ajo/state/data/data.tsv \
	/ajo/state/images/images.tsv \
	/ajo/state/ports/ports.tsv \
	/ajo/state/certs/certs.tsv \
	/ajo/state/security/security.tsv \
	/ajo/state/previews/previews.tsv
do
	if [ -s "$projection" ]; then PROJECTION_COUNT=$((PROJECTION_COUNT + 1)); fi
done
if [ "$PROJECTION_COUNT" -eq 9 ] && [ -s /ajo/logs/seeded-app/ctr.log ] &&
	[ -s /ajo/logs/stopped-app/ctr.log ] && [ -p /ajo/ops/requests ]; then
	pass '01 projection/log/FIFO world is complete'
else
	fail_assert '01 projection/log/FIFO world is complete'
fi

OPS_CAPTURE=$TMP/ops.capture
OPS_READY=$TMP/ops.ready
: > "$OPS_CAPTURE"

fake_agent() {
	exec 3<> /ajo/ops/requests
	: > "$OPS_READY"
	while IFS= read -r fake_line <&3; do
		printf '%s\n' "$fake_line" >> "$OPS_CAPTURE"
		fake_tab=$(printf '\t')
		fake_saved_ifs=$IFS
		IFS=$fake_tab
		# shellcheck disable=SC2086
		set -- $fake_line
		IFS=$fake_saved_ifs
		[ "$#" -ge 4 ] || continue
		fake_schema=$1
		fake_id=$2
		fake_verb=$3
		fake_app=$4
		fake_generated=$(date +%s)
		fake_stage=/ajo/state/ops/.last.$$.tmp
		{
			printf 'schema\tajo.ops.result/v1\n'
			printf 'generated\t%s\n' "$fake_generated"
			printf 'id\t%s\n' "$fake_id"
			printf 'verb\t%s\n' "$fake_verb"
			printf 'app\t%s\n' "$fake_app"
			if [ "$fake_schema" = ajo.ops.request/v1 ]; then
				printf 'status\tok\n'
				printf 'detail\tcompleted_by_fake_agent\n'
			else
				printf 'status\trefused\n'
				printf 'detail\tbad_schema\n'
			fi
		} > "$fake_stage"
		mv "$fake_stage" /ajo/state/ops/last.tsv
	done
}

(
	trap - 0 1 2 15
	fake_agent
) &
FAKE_PID=$!
if poll_exists "$OPS_READY"; then pass '01 fake ops reader is ready'
else fatal '01 fake ops reader is ready'
fi

BOOT_LOG=$TMP/admin.boot.log
(
	trap - 0 1 2 15
	export NODE_ENV=production
	export APP_URL=$BASE
	export APP_SECRET
	export DATABASE_PATH=admin.sqlite
	export TRUST_PROXY=false
	export AJO_TIMING=1
	export HOST=127.0.0.1
	export PORT=$PORT_NUMBER
	export AJO_DATA=/ajo/data
	export AJO_APPS_FILE=/ajo/state/apps/apps.tsv
	export AJO_BACKUP_RECEIPT=/ajo/data/backup-receipt.tsv
	export AJO_CERTS_FILE=/ajo/state/certs/certs.tsv
	export AJO_DATA_FILE=/ajo/state/data/data.tsv
	export AJO_IMAGES_FILE=/ajo/state/images/images.tsv
	export AJO_LOGS_DIR=/ajo/logs
	export AJO_MAIL_FILE=/ajo/data/mail.json
	export AJO_OPS_FIFO=/ajo/ops/requests
	export AJO_OPS_RESULT=/ajo/state/ops/last.tsv
	export AJO_ORIGINS=$BASE
	export AJO_PORTS_FILE=/ajo/state/ports/ports.tsv
	export AJO_PREVIEWS_FILE=/ajo/state/previews/previews.tsv
	export AJO_RP_ID=localhost
	export AJO_SECURITY_FILE=/ajo/state/security/security.tsv
	export AJO_STATE_FILE=/ajo/state/host.tsv
	export AJO_TICK_MS=60000
	exec "$ENGINE" "$ADMIN_ARTIFACT"
) > "$BOOT_LOG" 2>&1 &
SERVER_PID=$!

READY=0
READY_COUNT=0
while [ "$READY_COUNT" -lt 200 ]; do
	if curl --max-time 0.5 -sS -o /dev/null "$BASE/login" 2>/dev/null; then READY=1; break; fi
	if ! kill -0 "$SERVER_PID" 2>/dev/null; then break; fi
	READY_COUNT=$((READY_COUNT + 1))
	sleep 0.05
done
if [ "$READY" -eq 1 ] && kill -0 "$SERVER_PID" 2>/dev/null; then pass '02 admin engine listens'
else
	printf '%s\n' 'admin boot log:' >&2
	sed -n '1,240p' "$BOOT_LOG" >&2
	fatal '02 admin engine listens'
fi

if ! poll_contains "$BOOT_LOG" 'ajo_admin_bootstrap_invite'; then
	sed -n '1,240p' "$BOOT_LOG" >&2
	fatal '02 bootstrap Owner invitation is logged'
fi
CLAIM_PATH=$(awk -F '\t' '$1 == "ajo_admin_bootstrap_invite" { print $2; exit }' "$BOOT_LOG")
CLAIM_COUNT=$(awk -F '\t' '$1 == "ajo_admin_bootstrap_invite" { count++ } END { print count + 0 }' "$BOOT_LOG")
case "$CLAIM_PATH" in /claim/ajoinv_*) claim_shape=1 ;; *) claim_shape=0 ;; esac
if [ "$CLAIM_COUNT" -eq 1 ] && [ "$claim_shape" -eq 1 ]; then pass '02 exactly one bootstrap Owner claim URL'
else fail_assert '02 exactly one bootstrap Owner claim URL'
fi

RSS_BEFORE=$(rss_kib 2>/dev/null || printf '')
case "$RSS_BEFORE" in
	''|*[!0-9]*) RSS_BEFORE_NUMERIC=0; fail_assert '03 pre-flow engine VmRSS is numeric' ;;
	*) RSS_BEFORE_NUMERIC=1; pass "03 pre-flow engine VmRSS is numeric ($RSS_BEFORE KiB)" ;;
esac

ANON_HEADERS=$TMP/anon.headers
ANON_BODY=$TMP/anon.body
ANON_CODE=$(curl --max-time 5 -sS -D "$ANON_HEADERS" -o "$ANON_BODY" -w '%{http_code}' "$BASE/" 2> "$TMP/anon.error" || printf '000')
normalize_headers "$ANON_HEADERS" "$TMP/anon.headers.lower"
if [ "$ANON_CODE" = 302 ] && grep -Fx 'location: /login' "$TMP/anon.headers.lower" >/dev/null 2>&1; then
	pass '04 anonymous dashboard redirects to /login'
else
	fail_assert "04 anonymous dashboard redirects to /login (status $ANON_CODE)"
fi

LOGIN_HEADERS=$TMP/login.headers
LOGIN_BODY=$TMP/login.html
LOGIN_CODE=$(curl --max-time 5 -sS -D "$LOGIN_HEADERS" -o "$LOGIN_BODY" -w '%{http_code}' -H 'Accept: text/html' "$BASE/login" 2> "$TMP/login.error" || printf '000')
normalize_headers "$LOGIN_HEADERS" "$TMP/login.headers.lower"
if [ "$LOGIN_CODE" = 200 ] && grep -F 'Sign in with a passkey' "$LOGIN_BODY" >/dev/null 2>&1; then
	pass '05 /login SSR renders the passkey ceremony'
else
	fail_assert "05 /login SSR renders the passkey ceremony (status $LOGIN_CODE)"
fi

CLAIM_HEADERS=$TMP/claim.headers
CLAIM_BODY=$TMP/claim.html
CLAIM_CODE=$(curl --max-time 5 -sS -D "$CLAIM_HEADERS" -o "$CLAIM_BODY" -w '%{http_code}' -H 'Accept: text/html' "$BASE$CLAIM_PATH" 2> "$TMP/claim.error" || printf '000')
normalize_headers "$CLAIM_HEADERS" "$TMP/claim.headers.lower"
if [ "$CLAIM_CODE" = 200 ] && grep -F 'Claim your invitation' "$CLAIM_BODY" >/dev/null 2>&1 &&
	grep -F 'there is no password' "$CLAIM_BODY" >/dev/null 2>&1 &&
	grep -F 'Create account with a passkey' "$CLAIM_BODY" >/dev/null 2>&1; then
	pass '05 bootstrap /claim SSR proves registration is WebAuthn-only'
else
	fail_assert "05 bootstrap /claim SSR proves registration is WebAuthn-only (status $CLAIM_CODE)"
fi
security_headers '06 /login carries the exact dynamic security headers' "$TMP/login.headers.lower"
security_headers '06 /claim carries the exact dynamic security headers' "$TMP/claim.headers.lower"

JS_ASSET=$(sed -n 's/.*src="\(\/assets\/[^"?]*\.js\)".*/\1/p' "$LOGIN_BODY" | sed -n '1p')
CSS_ASSET=$(sed -n 's/.*href="\(\/assets\/[^"?]*\.css\)".*/\1/p' "$LOGIN_BODY" | sed -n '1p')
JS_CODE=000
CSS_CODE=000
if [ -n "$JS_ASSET" ]; then
	JS_CODE=$(curl --max-time 5 -sS -D "$TMP/js.headers" -o "$TMP/client.js" -w '%{http_code}' "$BASE$JS_ASSET" 2> "$TMP/js.error" || printf '000')
	normalize_headers "$TMP/js.headers" "$TMP/js.headers.lower"
else
	: > "$TMP/js.headers.lower"
fi
if [ -n "$CSS_ASSET" ]; then
	CSS_CODE=$(curl --max-time 5 -sS -D "$TMP/css.headers" -o "$TMP/client.css" -w '%{http_code}' "$BASE$CSS_ASSET" 2> "$TMP/css.error" || printf '000')
	normalize_headers "$TMP/css.headers" "$TMP/css.headers.lower"
else
	: > "$TMP/css.headers.lower"
fi
if [ "$JS_CODE" = 200 ] && [ "$CSS_CODE" = 200 ] && [ -s "$TMP/client.js" ] && [ -s "$TMP/client.css" ] &&
	grep -F 'content-type: text/javascript' "$TMP/js.headers.lower" >/dev/null 2>&1 &&
	grep -F 'content-type: text/css' "$TMP/css.headers.lower" >/dev/null 2>&1; then
	pass '07 generated JS and CSS assets return the declared MIME types'
else
	fail_assert "07 generated JS and CSS assets return the declared MIME types (js $JS_CODE, css $CSS_CODE)"
fi
security_headers '07 generated JS asset carries security headers' "$TMP/js.headers.lower"
security_headers '07 generated CSS asset carries security headers' "$TMP/css.headers.lower"

if AJO_DATA=/ajo/data "$ENGINE" "$SESSION_ARTIFACT" > "$TMP/session.out" 2> "$TMP/session.err"; then :
else
	sed -n '1,200p' "$TMP/session.err" >&2
	fatal '08 sealed auth helper exits successfully'
fi
SESSION=$(awk -F '\t' '$1 == "admin_session_ready" { print $2; exit }' "$TMP/session.out")
SESSION_COUNT=$(awk -F '\t' '$1 == "admin_session_ready" { count++ } END { print count + 0 }' "$TMP/session.out")
if [ "$SESSION_COUNT" -eq 1 ] && [ "$SESSION" = ajo-admin-engine-function-session-test-only-v1 ]; then
	pass '08 sealed helper creates the test-only Owner session'
else
	fail_assert '08 sealed helper creates the test-only Owner session'
fi

DASH_HEADERS=$TMP/dashboard.headers
DASH_BODY=$TMP/dashboard.html
DASH_CODE=$(curl --max-time 5 -sS -D "$DASH_HEADERS" -o "$DASH_BODY" -w '%{http_code}' \
	-H 'Accept: text/html' -H "Cookie: session=$SESSION" "$BASE/" 2> "$TMP/dashboard.error" || printf '000')
normalize_headers "$DASH_HEADERS" "$TMP/dashboard.headers.lower"
if [ "$DASH_CODE" = 200 ] && grep -F 'Engine Function Owner' "$DASH_BODY" >/dev/null 2>&1; then
	pass '08 injected Owner session authenticates the private dashboard'
else
	fail_assert "08 injected Owner session authenticates the private dashboard (status $DASH_CODE)"
fi
security_headers '08 authenticated dashboard carries security headers' "$TMP/dashboard.headers.lower"

if grep -F 'engine-function.ajo.test' "$DASH_BODY" >/dev/null 2>&1 &&
	grep -F 'SHA256:ENGINE_FUNCTION_HOST_KEY_TEST_ONLY' "$DASH_BODY" >/dev/null 2>&1 &&
	grep -F 'seeded-app' "$DASH_BODY" >/dev/null 2>&1 &&
	grep -F 'localhost/seeded-app:v1786000001' "$DASH_BODY" >/dev/null 2>&1 &&
	grep -F 'Up 42 minutes' "$DASH_BODY" >/dev/null 2>&1 &&
	grep -F 'https://seeded-app.engine-function.ajo.test' "$DASH_BODY" >/dev/null 2>&1; then
	pass '09 dashboard SSR renders seeded host/apps/ports values'
else
	fail_assert '09 dashboard SSR renders seeded host/apps/ports values'
fi
if grep -F 'certificate renewal is failing for seeded-app.engine-function.ajo.test' "$DASH_BODY" >/dev/null 2>&1 &&
	grep -F 'CVE-2026-4242' "$DASH_BODY" >/dev/null 2>&1 &&
	grep -F 'preview pr-42.seeded-app expires tomorrow' "$DASH_BODY" >/dev/null 2>&1; then
	pass '09 dashboard watchdog renders cert/security/preview projections'
else
	fail_assert '09 dashboard watchdog renders cert/security/preview projections'
fi

DASH_JSON_CODE=$(curl --max-time 5 -sS -D "$TMP/dashboard-json.headers" -o "$TMP/dashboard.json" -w '%{http_code}' \
	-H 'Accept: application/json' -H "Cookie: session=$SESSION" "$BASE/" 2> "$TMP/dashboard-json.error" || printf '000')
if [ "$DASH_JSON_CODE" = 200 ] && grep -F '"memory":{"total":' "$TMP/dashboard.json" >/dev/null 2>&1 &&
	grep -F '"load":[' "$TMP/dashboard.json" >/dev/null 2>&1 &&
	grep -F '"uptime":' "$TMP/dashboard.json" >/dev/null 2>&1 &&
	grep -F '"cpus":' "$TMP/dashboard.json" >/dev/null 2>&1 &&
	grep -F '"rss":' "$TMP/dashboard.json" >/dev/null 2>&1 &&
	grep -F '"detail":"seeded_before_harness"' "$TMP/dashboard.json" >/dev/null 2>&1; then
	pass '10 dashboard JSON contains real /proc/process metrics and the initial ops result'
else
	fail_assert "10 dashboard JSON contains real /proc/process metrics and the initial ops result (status $DASH_JSON_CODE)"
fi

DETAIL_HTML_CODE=$(curl --max-time 5 -sS -D "$TMP/detail-html.headers" -o "$TMP/detail.html" -w '%{http_code}' \
	-H 'Accept: text/html' -H "Cookie: session=$SESSION" "$BASE/apps/seeded-app" 2> "$TMP/detail-html.error" || printf '000')
if [ "$DETAIL_HTML_CODE" = 200 ] && grep -F 'localhost/seeded-app:v1786000001' "$TMP/detail.html" >/dev/null 2>&1 &&
	grep -F 'Up 42 minutes' "$TMP/detail.html" >/dev/null 2>&1 &&
	grep -F 'https://seeded-app.engine-function.ajo.test' "$TMP/detail.html" >/dev/null 2>&1; then
	pass '11 per-App SSR renders the seeded overview'
else
	fail_assert "11 per-App SSR renders the seeded overview (status $DETAIL_HTML_CODE)"
fi

DETAIL_CODE=$(curl --max-time 5 -sS -D "$TMP/detail.headers" -o "$TMP/detail.json" -w '%{http_code}' \
	-H 'Accept: application/json' -H "Cookie: session=$SESSION" "$BASE/apps/seeded-app" 2> "$TMP/detail.error" || printf '000')
if [ "$DETAIL_CODE" = 200 ] && grep -F 'ENGINE_FUNCTION_LOG_TAIL seeded-app diagnostic line' "$TMP/detail.json" >/dev/null 2>&1 &&
	grep -F '"bytes":167936' "$TMP/detail.json" >/dev/null 2>&1 &&
	grep -F 'sha256:feedface0001' "$TMP/detail.json" >/dev/null 2>&1 &&
	grep -F '"port":8081' "$TMP/detail.json" >/dev/null 2>&1; then
	pass '11 per-App JSON carries seeded log tail/data/image/port'
else
	fail_assert "11 per-App JSON carries seeded log tail/data/image/port (status $DETAIL_CODE)"
fi

OPS_CODE=$(curl --max-time 5 -sS -D "$TMP/operate.headers" -o "$TMP/operate.json" -w '%{http_code}' \
	-H 'Accept: application/json' -H 'Content-Type: application/json' -H "Origin: $BASE" \
	-H "Cookie: session=$SESSION" --data-binary '{"verb":"restart","app":"seeded-app"}' \
	"$BASE/?/operate" 2> "$TMP/operate.error" || printf '000')
OPS_ID=$(sed -n 's/.*"id":"\([0-9a-f][0-9a-f]*\)".*/\1/p' "$TMP/operate.json" | sed -n '1p')
case "$OPS_ID" in ''|*[!0-9a-f]*) ops_id_valid=0 ;; *) if [ "${#OPS_ID}" -eq 16 ]; then ops_id_valid=1; else ops_id_valid=0; fi ;; esac
if [ "$OPS_CODE" = 200 ] && [ "$ops_id_valid" -eq 1 ]; then pass '12 restart action returns a 16-hex request id'
else fail_assert "12 restart action returns a 16-hex request id (status $OPS_CODE)"
fi

printf 'ajo.ops.request/v1\t%s\trestart\tseeded-app\n' "$OPS_ID" > "$TMP/ops.expected"
if [ -n "$OPS_ID" ] && poll_equal "$TMP/ops.expected" "$OPS_CAPTURE"; then
	pass '13 FIFO capture is exactly the typed restart protocol line'
else
	fail_assert '13 FIFO capture is exactly the typed restart protocol line'
fi
if [ -n "$OPS_ID" ] && poll_contains /ajo/state/ops/last.tsv "$OPS_ID" &&
	grep -F 'status	ok' /ajo/state/ops/last.tsv >/dev/null 2>&1 &&
	grep -F 'detail	completed_by_fake_agent' /ajo/state/ops/last.tsv >/dev/null 2>&1; then
	pass '14 fake agent publishes the matching plausible result projection'
else
	fail_assert '14 fake agent publishes the matching plausible result projection'
fi

if [ ! -e /ajo/data/mail.json ]; then pass '15 mail.json is absent before the channel action'
else fail_assert '15 mail.json is absent before the channel action'
fi
MAIL_CODE=$(curl --max-time 5 -sS -D "$TMP/mail.headers" -o "$TMP/mail.json" -w '%{http_code}' \
	-H 'Accept: application/json' -H 'Content-Type: application/json' -H "Origin: $BASE" \
	-H "Cookie: session=$SESSION" \
	--data-binary '{"key":"re_engine_function_test_only","from":"alerts@engine-function.test","to":"owner@engine-function.test"}' \
	"$BASE/config?/channel" 2> "$TMP/mail.error" || printf '000')
if [ "$MAIL_CODE" = 200 ] && grep -F '"label":"resend"' "$TMP/mail.json" >/dev/null 2>&1 &&
	grep -F '"topics":["host"]' "$TMP/mail.json" >/dev/null 2>&1 &&
	! grep -F 're_engine_function_test_only' "$TMP/mail.json" >/dev/null 2>&1; then
	pass '15 authenticated mail channel action succeeds without returning its key'
else
	fail_assert "15 authenticated mail channel action succeeds without returning its key (status $MAIL_CODE)"
fi
printf '{\n\t"provider": "resend",\n\t"key": "re_engine_function_test_only",\n\t"from": "alerts@engine-function.test",\n\t"to": "owner@engine-function.test"\n}\n' > "$TMP/mail.expected"
MAIL_MODE=$(stat -c '%a' /ajo/data/mail.json 2>/dev/null || printf '')
MAIL_TEMPS=$(find /ajo/data -maxdepth 1 -type f -name '.ajo-*.tmp' -print 2>/dev/null | wc -l | tr -d ' ')
if [ -s /ajo/data/mail.json ] && cmp -s "$TMP/mail.expected" /ajo/data/mail.json &&
	[ "$MAIL_MODE" = 600 ] && [ "$MAIL_TEMPS" = 0 ]; then
	pass '16 mail.json is atomically published whole at mode 0600 with no temp residue'
else
	fail_assert "16 mail.json is atomically published whole at mode 0600 with no temp residue (mode ${MAIL_MODE:-empty}, temps $MAIL_TEMPS)"
fi

: > "$TMP/sse.body"
: > "$TMP/sse.headers"
(
	trap - 0 1 2 15
	exec curl --max-time 8 -sS -N -D "$TMP/sse.headers" -o "$TMP/sse.body" \
		-H 'Accept: text/event-stream' -H "Cookie: session=$SESSION" "$BASE/"
) 2> "$TMP/sse.error" &
SSE_PID=$!
if poll_contains "$TMP/sse.headers" 'text/event-stream'; then
	normalize_headers "$TMP/sse.headers" "$TMP/sse.headers.lower"
	if grep -F 'http/1.1 200' "$TMP/sse.headers.lower" >/dev/null 2>&1 &&
		grep -Fx 'content-type: text/event-stream' "$TMP/sse.headers.lower" >/dev/null 2>&1 &&
		grep -Fx 'x-accel-buffering: no' "$TMP/sse.headers.lower" >/dev/null 2>&1; then
		pass '17 authenticated SSE opens with streaming headers'
	else
		fail_assert '17 authenticated SSE opens with streaming headers'
	fi
	security_headers '17 authenticated SSE carries security headers' "$TMP/sse.headers.lower"
else
	fail_assert '17 authenticated SSE opens before timeout'
fi

render_fixture apps.updated.tsv.in "$TMP/apps.updated.tsv"
cp "$TMP/apps.updated.tsv" /ajo/state/apps/.apps.function.tmp
mv /ajo/state/apps/.apps.function.tmp /ajo/state/apps/apps.tsv
if poll_contains "$TMP/sse.body" 'SSE-WATCH-UPDATE'; then
	pass '18 watched atomic apps rename streams SSE-WATCH-UPDATE'
else
	fail_assert '18 watched atomic apps rename streams SSE-WATCH-UPDATE'
fi
stop_process "$SSE_PID"
SSE_PID=

RSS_AFTER=$(rss_kib 2>/dev/null || printf '')
case "$RSS_AFTER" in
	''|*[!0-9]*) fail_assert '19 post-flow engine VmRSS is numeric' ;;
	*)
		if [ "$RSS_BEFORE_NUMERIC" -eq 1 ]; then
			RSS_DELTA=$((RSS_AFTER - RSS_BEFORE))
			pass "19 RSS recorded before=$RSS_BEFORE KiB after=$RSS_AFTER KiB delta=$RSS_DELTA KiB"
		else
			pass "19 post-flow engine VmRSS is numeric ($RSS_AFTER KiB; pre-flow value unavailable)"
		fi
		;;
esac

if [ "$FAILURES" -eq 0 ]; then
	printf 'RESULT PASS all engine function assertions passed\n'
	exit 0
fi
printf 'RESULT FAIL %s engine function assertion(s) failed\n' "$FAILURES"
exit 1
