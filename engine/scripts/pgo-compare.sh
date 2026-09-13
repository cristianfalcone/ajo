#!/bin/sh
# Compare the guarded Clang plain and PGO ajo binaries on app-serving evidence.
set -eu
# No noglob: /proc process identity and footprint capture depend on globs.
LC_ALL=C
export LC_ALL

REPO=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
WORK=/root/ajo
PLAIN=$WORK/bin/ajo-engine-release-stripped
PGO=$WORK/bin/ajo-engine-pgo-stripped
READY=$WORK/pgo/ready.tsv
COMPILER=$WORK/bin/ajo-engine-compiler
DEMO_DESCRIPTOR=${AJO_DEMO_DESCRIPTOR:-$REPO/../ajo-kit/packages/demo/.ajo/compiler.json}
ADMIN_DESCRIPTOR=${AJO_ADMIN_DESCRIPTOR:-$REPO/../ajo-server/packages/admin/.ajo/compiler.json}
ADMIN_FIXTURES=${AJO_ADMIN_FIXTURES:-$REPO/../ajo-server/packages/admin/tests/engine/fixtures}
. "$REPO/scripts/p6-world.sh"
REQUESTS=50
OUTPUT=
TEMP=
WORLD_CREATED=0
SERVER_PID=
LAUNCH_PID=
COMPLETE=0

fatal() {
	printf '[ajo] [error] pgo compare: %s\n' "$1" >&2
	exit 1
}

stop_server() {
	[ -n "$SERVER_PID" ] || return 0
	if kill -0 "$SERVER_PID" 2>/dev/null; then
		kill "$SERVER_PID" 2>/dev/null || fatal "cannot stop server pid $SERVER_PID"
		stop_count=0
		while kill -0 "$SERVER_PID" 2>/dev/null && [ "$stop_count" -lt 100 ]; do
			stop_count=$((stop_count + 1))
			sleep 0.05
		done
		kill -0 "$SERVER_PID" 2>/dev/null && fatal "server pid $SERVER_PID did not shut down cleanly"
	fi
	if [ -n "$LAUNCH_PID" ]; then
		set +e
		wait "$LAUNCH_PID" 2>/dev/null
		wait_status=$?
		set -e
		[ "$wait_status" -eq 0 ] || fatal "server launcher exited $wait_status"
	fi
	SERVER_PID=
	LAUNCH_PID=
}

cleanup() {
	cleanup_status=$?
	trap - 0 1 2 15
	set +e
	if [ -n "$SERVER_PID" ] && kill -0 "$SERVER_PID" 2>/dev/null; then kill "$SERVER_PID" 2>/dev/null; fi
	if [ -n "$LAUNCH_PID" ]; then wait "$LAUNCH_PID" 2>/dev/null; fi
	if [ "$WORLD_CREATED" -eq 1 ] && [ -d /ajo ]; then p6_admin_world_remove; fi
	if [ "$COMPLETE" -ne 1 ] && [ -n "$TEMP" ] && [ -d "$TEMP" ]; then rm -rf "$TEMP"; fi
	exit "$cleanup_status"
}
trap cleanup 0
trap 'exit 129' 1
trap 'exit 130' 2
trap 'exit 143' 15

while [ "$#" -gt 0 ]; do
	case "$1" in
	--plain) [ "$#" -ge 2 ] || fatal 'missing --plain value'; PLAIN=$2; shift 2 ;;
	--pgo) [ "$#" -ge 2 ] || fatal 'missing --pgo value'; PGO=$2; shift 2 ;;
	--requests) [ "$#" -ge 2 ] || fatal 'missing --requests value'; REQUESTS=$2; shift 2 ;;
	--output) [ "$#" -ge 2 ] || fatal 'missing --output value'; OUTPUT=$2; shift 2 ;;
	*) fatal "unknown argument: $1" ;;
	esac
done

[ "$(cat /etc/alpine-release 2>/dev/null)" = 3.24.1 ] ||
	fatal 'requires the Alpine 3.24.1 ajo-builder'
case "$REQUESTS" in ''|*[!0-9]*) fatal 'request count must be numeric' ;; esac
[ "$REQUESTS" -ge 1 ] || fatal 'request count must be positive'
[ -x "$PLAIN" ] || fatal "plain Clang binary is missing: $PLAIN"
[ -x "$PGO" ] || fatal "PGO binary is missing: $PGO"
[ -x "$COMPILER" ] || fatal 'compiler is missing; run scripts/build.sh compiler'
[ -f "$READY" ] || fatal 'PGO ready record is missing; run scripts/pgo.sh'
[ -f "$DEMO_DESCRIPTOR" ] || fatal 'demo staging descriptor is missing'
[ -f "$ADMIN_DESCRIPTOR" ] || fatal 'admin staging descriptor is missing'
[ -d "$ADMIN_FIXTURES" ] || fatal 'admin fixtures are missing'
[ ! -e /ajo ] || fatal '/ajo already exists; refusing to replace its contents'
for tool in awk curl find grep readlink sed sha256sum sort stat tr; do
	command -v "$tool" >/dev/null 2>&1 || fatal "$tool is required"
done

PLAIN=$(readlink -f "$PLAIN")
PGO=$(readlink -f "$PGO")
EXPECTED_PLAIN=$(awk -F '\t' '$1 == "ajo-pgo-ready/v1" && $2 == "plain-executable-sha256" { print $3; exit }' "$READY")
EXPECTED_PGO=$(awk -F '\t' '$1 == "ajo-pgo-ready/v1" && $2 == "pgo-executable-sha256" { print $3; exit }' "$READY")
ACTUAL_PLAIN=$(sha256sum "$PLAIN" | awk '{ print $1 }')
ACTUAL_PGO=$(sha256sum "$PGO" | awk '{ print $1 }')
[ -n "$EXPECTED_PLAIN" ] && [ -n "$EXPECTED_PGO" ] || fatal 'PGO ready record is incomplete'
[ "$ACTUAL_PLAIN" = "$EXPECTED_PLAIN" ] || fatal 'plain binary does not match the PGO run snapshot'
[ "$ACTUAL_PGO" = "$EXPECTED_PGO" ] || fatal 'PGO binary does not match the ready record'

if [ -z "$OUTPUT" ]; then OUTPUT=$WORK/pgo/compare-$(date -u +%Y%m%dT%H%M%SZ)-$$; fi
[ ! -e "$OUTPUT" ] || fatal "output already exists: $OUTPUT"
TEMP=$OUTPUT.tmp.$$
[ ! -e "$TEMP" ] || fatal "temporary output already exists: $TEMP"
mkdir -p "$TEMP/artifacts" "$TEMP/footprint" "$TEMP/timing" "$TEMP/data"
REPORT=$TEMP/report.tsv
printf 'ajo-pgo-compare/v1\tkind\tapp\tvariant\trun\tkey\tvalue\tunit\tnote\n' > "$REPORT"

append() {
	printf 'ajo-pgo-compare/v1\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
		"$1" "$2" "$3" "$4" "$5" "$6" "$7" "$8" >> "$REPORT"
}

printf '[ajo] resealing comparison artifacts\n'
"$COMPILER" --input "$DEMO_DESCRIPTOR" --output "$TEMP/artifacts/demo"
"$COMPILER" --input "$ADMIN_DESCRIPTOR" --output "$TEMP/artifacts/admin"

append binary all plain 0 bytes "$(stat -c %s "$PLAIN")" bytes exact
append binary all pgo 0 bytes "$(stat -c %s "$PGO")" bytes exact
append binary all plain 0 sha256 "$ACTUAL_PLAIN" sha256 exact
append binary all pgo 0 sha256 "$ACTUAL_PGO" sha256 exact

summarize_footprint() {
	app=$1
	variant=$2
	report=$3
	awk -F '\t' -v app="$app" -v variant="$variant" '
		$1 == "ajo-footprint/v1" && ($5 == "absolute" || $5 == "delta") &&
			($6 ~ /\.Rss$/ || $6 ~ /\.Pss$/) {
			printf "ajo-pgo-compare/v1\tfootprint\t%s\t%s\t%s\t%s.%s\t%s\t%s\texact\n", app, variant, $3, $4, $6, $7, $8
		}
	' "$report" >> "$REPORT"
}

printf '[ajo] footprint: demo plain\n'
APP_SECRET=ajo-e2e-only-secret-000000000001 \
	AJO_E2E_CONTROL=ajo-e2e-only-secret-000000000001 DATABASE_PATH=e2e.sqlite \
	sh "$REPO/scripts/footprint.sh" --runtime "$PLAIN" --artifact "$TEMP/artifacts/demo" \
		--descriptor "$DEMO_DESCRIPTOR" --name demo-plain --output "$TEMP/footprint/demo-plain" \
		--port 18081 --host 0.0.0.0 --request-path /login --data-parent "$TEMP/data"
printf '[ajo] footprint: demo PGO\n'
APP_SECRET=ajo-e2e-only-secret-000000000001 \
	AJO_E2E_CONTROL=ajo-e2e-only-secret-000000000001 DATABASE_PATH=e2e.sqlite \
	sh "$REPO/scripts/footprint.sh" --runtime "$PGO" --artifact "$TEMP/artifacts/demo" \
		--descriptor "$DEMO_DESCRIPTOR" --name demo-pgo --output "$TEMP/footprint/demo-pgo" \
		--port 18081 --host 0.0.0.0 --request-path /login --data-parent "$TEMP/data"
summarize_footprint demo plain "$TEMP/footprint/demo-plain/report.tsv"
summarize_footprint demo pgo "$TEMP/footprint/demo-pgo/report.tsv"

create_world() {
	p6_admin_world_create "$ADMIN_FIXTURES"
	WORLD_CREATED=1
}

admin_environment() {
	admin_port=$1
	export APP_SECRET=admin-pgo-compare-test-only-secret-000000000000
	export DATABASE_PATH=admin.sqlite TRUST_PROXY=false
	export AJO_APPS_FILE=/ajo/state/apps/apps.tsv AJO_BACKUP_RECEIPT=/ajo/data/backup-receipt.tsv
	export AJO_CERTS_FILE=/ajo/state/certs/certs.tsv AJO_DATA_FILE=/ajo/state/data/data.tsv
	export AJO_IMAGES_FILE=/ajo/state/images/images.tsv AJO_LOGS_DIR=/ajo/logs
	export AJO_MAIL_FILE=/ajo/data/mail.json AJO_OPS_FIFO=/ajo/ops/requests
	export AJO_OPS_RESULT=/ajo/state/ops/last.tsv AJO_ORIGINS="http://127.0.0.1:$admin_port"
	export AJO_PORTS_FILE=/ajo/state/ports/ports.tsv AJO_PREVIEWS_FILE=/ajo/state/previews/previews.tsv
	export AJO_RP_ID=localhost AJO_SECURITY_FILE=/ajo/state/security/security.tsv
	export AJO_STATE_FILE=/ajo/state/host.tsv AJO_TICK_MS=60000
}

create_world
admin_environment 18082
printf '[ajo] footprint: admin plain\n'
sh "$REPO/scripts/footprint.sh" --runtime "$PLAIN" --artifact "$TEMP/artifacts/admin" \
	--descriptor "$ADMIN_DESCRIPTOR" --name admin-plain --output "$TEMP/footprint/admin-plain" \
	--port 18082 --request-path /login --data-parent /ajo/data
printf '[ajo] footprint: admin PGO\n'
sh "$REPO/scripts/footprint.sh" --runtime "$PGO" --artifact "$TEMP/artifacts/admin" \
	--descriptor "$ADMIN_DESCRIPTOR" --name admin-pgo --output "$TEMP/footprint/admin-pgo" \
	--port 18082 --request-path /login --data-parent /ajo/data
summarize_footprint admin plain "$TEMP/footprint/admin-plain/report.tsv"
summarize_footprint admin pgo "$TEMP/footprint/admin-pgo/report.tsv"

resolve_server_pid() {
	runtime=$1
	data=$2
	for process in /proc/[0-9]*; do
		[ "$(readlink "$process/exe" 2>/dev/null)" = "$runtime" ] || continue
		if tr '\0' '\n' < "$process/environ" 2>/dev/null | grep -qx "AJO_DATA=$data"; then
			printf %s "${process#/proc/}"
			return 0
		fi
	done
	return 1
}

start_server() {
	runtime=$1
	artifact=$2
	data=$3
	port=$4
	secret=$5
	log=$6
	host=$7
	base=http://127.0.0.1:$port
	pidfile=$log.pid
	[ ! -e "$data" ] || fatal "timing data directory already exists: $data"
	mkdir -p "$data"
	sh -c 'printf %s "$$" > "$2"
		export NODE_ENV=production HOST="$7"
		export PORT="$3" APP_URL="$4" APP_SECRET="$5" AJO_DATA="$6"
		exec "$0" "$1"' "$runtime" "$artifact" "$pidfile" "$port" "$base" "$secret" "$data" "$host" \
		> "$log" 2>&1 &
	# $! is retained only to reap the launcher. As in footprint.sh, the serving
	# pid is resolved below by executable plus this run's unique AJO_DATA.
	LAUNCH_PID=$!
	pid_count=0
	while [ "$pid_count" -lt 100 ]; do
		[ -s "$pidfile" ] && break
		pid_count=$((pid_count + 1))
		sleep 0.05
	done
	[ -s "$pidfile" ] || fatal 'server pidfile was not written'
	hint=$(cat "$pidfile")
	ready=0
	ready_count=0
	while [ "$ready_count" -lt 200 ]; do
		if curl --max-time 0.5 -sS -o /dev/null "$base/login" 2>/dev/null; then ready=1; break; fi
		kill -0 "$hint" 2>/dev/null || break
		ready_count=$((ready_count + 1))
		sleep 0.05
	done
	if [ "$ready" -ne 1 ]; then
		sed -n '1,240p' "$log" >&2
		fatal "server did not become ready on port $port"
	fi
	resolved=$(resolve_server_pid "$runtime" "$data") && [ -n "$resolved" ] ||
		fatal 'cannot resolve serving process by executable and AJO_DATA identity'
	SERVER_PID=$resolved
}

time_series() {
	app=$1
	variant=$2
	run=$3
	runtime=$4
	artifact=$5
	port=$6
	data=$7
	secret=$8
	host=$9
	trace=$TEMP/timing/$app-$variant-$run.tsv
	log=$TEMP/timing/$app-$variant-$run.log
	start_server "$runtime" "$artifact" "$data" "$port" "$secret" "$log" "$host"
	printf 'ajo-pgo-timing/v1\trequest\tstatus\tbody-sha256\ttime-seconds\n' > "$trace"
	request=1
	while [ "$request" -le "$REQUESTS" ]; do
		body=$TEMP/timing/$app-$variant-$run.body
		result=$(curl --max-time 5 -sS -o "$body" -w '%{http_code}\t%{time_total}' \
			"http://127.0.0.1:$port/login") || fatal "$app $variant timing request $request failed"
		tab=$(printf '\t')
		status=${result%%"$tab"*}
		seconds=${result#*"$tab"}
		[ "$status" = 200 ] || fatal "$app $variant timing request $request returned $status"
		[ -s "$body" ] || fatal "$app $variant timing request $request returned an empty body"
		printf 'ajo-pgo-timing/v1\t%s\t%s\t%s\t%s\n' "$request" "$status" \
			"$(sha256sum "$body" | awk '{ print $1 }')" "$seconds" >> "$trace"
		request=$((request + 1))
	done
	stop_server
	milliseconds=$(awk -F '\t' 'NR > 1 { total += $5 } END { printf "%.3f", total * 1000 }' "$trace")
	case "$milliseconds" in ''|*[!0-9.]*) fatal 'timing total is invalid' ;; esac
	printf '%s\n' "$milliseconds" >> "$TEMP/timing/$app-$variant.samples"
	append timing "$app" "$variant" "$run" sequential-login-series "$milliseconds" ms host-indicative-curl-wall-sum
	append timing "$app" "$variant" "$run" completed-requests "$REQUESTS" count exact
}

time_app() {
	app=$1
	artifact=$2
	port=$3
	if [ "$app" = demo ]; then
		secret=ajo-e2e-only-secret-000000000001
		host=0.0.0.0
		export DATABASE_PATH=e2e.sqlite AJO_E2E_CONTROL=ajo-e2e-only-secret-000000000001
		parent=$TEMP/data
	else
		secret=admin-pgo-compare-test-only-secret-000000000000
		host=127.0.0.1
		admin_environment "$port"
		parent=/ajo/data
	fi
	: > "$TEMP/timing/$app-plain.samples"
	: > "$TEMP/timing/$app-pgo.samples"
	run=1
	while [ "$run" -le 3 ]; do
		if [ $((run % 2)) -eq 1 ]; then
			time_series "$app" plain "$run" "$PLAIN" "$artifact" "$port" \
				"$parent/timing-$app-plain-$run" "$secret" "$host"
			time_series "$app" pgo "$run" "$PGO" "$artifact" "$port" \
				"$parent/timing-$app-pgo-$run" "$secret" "$host"
		else
			time_series "$app" pgo "$run" "$PGO" "$artifact" "$port" \
				"$parent/timing-$app-pgo-$run" "$secret" "$host"
			time_series "$app" plain "$run" "$PLAIN" "$artifact" "$port" \
				"$parent/timing-$app-plain-$run" "$secret" "$host"
		fi
		run=$((run + 1))
	done
	plain_median=$(sort -n "$TEMP/timing/$app-plain.samples" | sed -n '2p')
	pgo_median=$(sort -n "$TEMP/timing/$app-pgo.samples" | sed -n '2p')
	[ -n "$plain_median" ] && [ -n "$pgo_median" ] || fatal "$app timing median is empty"
	append timing "$app" plain median sequential-login-series "$plain_median" ms host-indicative-curl-wall-sum
	append timing "$app" pgo median sequential-login-series "$pgo_median" ms host-indicative-curl-wall-sum
}

printf '[ajo] timing: demo (%s sequential /login requests, median of 3)\n' "$REQUESTS"
time_app demo "$TEMP/artifacts/demo" 18083
printf '[ajo] timing: admin (%s sequential /login requests, median of 3)\n' "$REQUESTS"
time_app admin "$TEMP/artifacts/admin" 18084

rm -rf "$TEMP/data"
cp "$READY" "$TEMP/pgo-ready.tsv"
mv "$TEMP" "$OUTPUT"
COMPLETE=1
printf '[ajo] plain Clang stripped: %s bytes\n' "$(stat -c %s "$PLAIN")"
printf '[ajo] PGO stripped: %s bytes\n' "$(stat -c %s "$PGO")"
printf '[ajo] PGO comparison: %s/report.tsv\n' "$OUTPUT"
printf '[ajo] timing label: host-indicative; repeat the landing decision in the canonical Alpine 3.24.1 target environment\n'
