#!/bin/sh
# Canonical-builder attribution for one freshly sealed serving artifact.
set -eu
# No noglob here: the pid/fd inspection depends on /proc globs expanding.
LC_ALL=C
export LC_ALL

RUNTIME=/root/ajo/bin/ajo-engine
ARTIFACT=
NAME=
OUTPUT=
PORT=
REQUEST_PATH=/login
HOST_ADDRESS=127.0.0.1
RUNS=3
IDLE_SECONDS=2
DATA_PARENT=
DESCRIPTOR=

fatal() {
	printf '[ajo] [error] %s\n' "$1" >&2
	exit 1
}

while [ "$#" -gt 0 ]; do
	case "$1" in
		--runtime) [ "$#" -ge 2 ] || fatal 'missing --runtime value'; RUNTIME=$2; shift 2 ;;
		--artifact) [ "$#" -ge 2 ] || fatal 'missing --artifact value'; ARTIFACT=$2; shift 2 ;;
		--name) [ "$#" -ge 2 ] || fatal 'missing --name value'; NAME=$2; shift 2 ;;
		--output) [ "$#" -ge 2 ] || fatal 'missing --output value'; OUTPUT=$2; shift 2 ;;
		--port) [ "$#" -ge 2 ] || fatal 'missing --port value'; PORT=$2; shift 2 ;;
		--request-path) [ "$#" -ge 2 ] || fatal 'missing --request-path value'; REQUEST_PATH=$2; shift 2 ;;
		--host) [ "$#" -ge 2 ] || fatal 'missing --host value'; HOST_ADDRESS=$2; shift 2 ;;
		--runs) [ "$#" -ge 2 ] || fatal 'missing --runs value'; RUNS=$2; shift 2 ;;
		--idle-seconds) [ "$#" -ge 2 ] || fatal 'missing --idle-seconds value'; IDLE_SECONDS=$2; shift 2 ;;
		--data-parent) [ "$#" -ge 2 ] || fatal 'missing --data-parent value'; DATA_PARENT=$2; shift 2 ;;
		--descriptor) [ "$#" -ge 2 ] || fatal 'missing --descriptor value'; DESCRIPTOR=$2; shift 2 ;;
		*) fatal "unknown footprint argument: $1" ;;
	esac
done

[ "$(cat /etc/alpine-release 2>/dev/null)" = 3.24.1 ] ||
	fatal 'footprint capture requires Alpine 3.24.1'
[ -n "$ARTIFACT" ] && [ -d "$ARTIFACT" ] || fatal 'artifact directory is missing'
[ -n "$NAME" ] || fatal 'artifact name is missing'
[ -n "$OUTPUT" ] || fatal 'output directory is missing'
[ -n "$PORT" ] || fatal 'port is missing'
case "$NAME" in ''|*[!a-z0-9-]*) fatal 'artifact name must contain only a-z, 0-9, and -' ;; esac
case "$PORT" in ''|*[!0-9]*) fatal 'port must be numeric' ;; esac
case "$RUNS" in ''|*[!0-9]*) fatal 'runs must be numeric' ;; esac
[ "$PORT" -ge 1024 ] && [ "$PORT" -le 65535 ] || fatal 'port is outside 1024-65535'
[ "$RUNS" -ge 1 ] || fatal 'runs must be positive'
[ "${REQUEST_PATH#/}" != "$REQUEST_PATH" ] || fatal 'request path must be absolute'
case "$HOST_ADDRESS" in 127.0.0.1|0.0.0.0) ;; *) fatal 'host must be 127.0.0.1 or 0.0.0.0' ;; esac
[ -x "$RUNTIME" ] || fatal 'runtime is missing or not executable'
[ -n "$DESCRIPTOR" ] && [ -f "$DESCRIPTOR" ] || fatal 'descriptor is missing'
[ -f "$ARTIFACT/manifest.json" ] && [ -f "$ARTIFACT/scan.json" ] ||
	fatal 'schema-3 artifact evidence is incomplete'
[ ! -e "$OUTPUT" ] || fatal 'output already exists'
for TOOL in awk basename cp curl dirname env find readlink sed sha256sum sort; do
	command -v "$TOOL" >/dev/null 2>&1 || fatal "$TOOL is required"
done

RUNTIME=$(readlink -f "$RUNTIME")
ARTIFACT=$(readlink -f "$ARTIFACT")
DESCRIPTOR=$(readlink -f "$DESCRIPTOR")
if [ -n "$DATA_PARENT" ]; then
	[ -d "$DATA_PARENT" ] || fatal 'data parent is missing'
	DATA_PARENT=$(readlink -f "$DATA_PARENT")
fi
PARENT=$(dirname "$OUTPUT")
mkdir -p "$PARENT"
TEMP="$OUTPUT.tmp.$$"
[ ! -e "$TEMP" ] || fatal 'temporary output already exists'
mkdir "$TEMP"
REPORT="$TEMP/report.tsv"
printf 'ajo-footprint/v1\tartifact\trun\tcheckpoint\tkind\tkey\tvalue\tunit\n' > "$REPORT"
SERVER_PID=
COMPLETE=0

stop_server() {
	[ -n "$SERVER_PID" ] || return 0
	if kill -0 "$SERVER_PID" 2>/dev/null; then
		if ! kill "$SERVER_PID" 2>/dev/null; then :; fi
		stop_count=0
		while kill -0 "$SERVER_PID" 2>/dev/null && [ "$stop_count" -lt 100 ]; do
			stop_count=$((stop_count + 1))
			sleep 0.05
		done
		if kill -0 "$SERVER_PID" 2>/dev/null; then
			if ! kill -9 "$SERVER_PID" 2>/dev/null; then :; fi
		fi
	fi
	if ! wait "$SERVER_PID" 2>/dev/null; then :; fi
	SERVER_PID=
}

cleanup() {
	cleanup_status=$?
	trap - 0 1 2 15
	set +e
	stop_server
	if [ "$COMPLETE" -ne 1 ] && [ -n "$TEMP" ] && [ -d "$TEMP" ]; then rm -rf "$TEMP"; fi
	exit "$cleanup_status"
}
trap cleanup 0
trap 'exit 129' 1
trap 'exit 130' 2
trap 'exit 143' 15

append() {
	printf 'ajo-footprint/v1\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
		"$NAME" "$1" "$2" "$3" "$4" "$5" "$6" >> "$REPORT"
}

port_listening() {
	port_hex=$(printf '%04X' "$PORT")
	for descriptor in /proc/$SERVER_PID/fd/*; do
		link=$(readlink "$descriptor" 2>/dev/null) || continue
		case "$link" in socket:\[*\]) inode=${link#socket:\[}; inode=${inode%\]} ;; *) continue ;; esac
		for table in /proc/net/tcp /proc/net/tcp6; do
			[ -r "$table" ] || continue
			if awk -v port=":$port_hex" -v inode="$inode" \
				'$2 ~ port "$" && $4 == "0A" && $10 == inode { found = 1 } END { exit !found }' \
				"$table"; then return 0; fi
		done
	done
	return 1
}

attribute_maps() {
	smaps=$1
	groups=$2
	mappings=$3
	stack_ranges=$4
	awk -v executable="$RUNTIME" -v groups="$groups" -v mappings="$mappings" \
		-v stack_ranges="$stack_ranges" '
		function clear_map( metric) {
			for (metric in current) delete current[metric]
		}
		function classify(address, path, permissions) {
			if (path == executable) return permissions ~ /x/ ? "ajo-text" : "ajo-data"
			if (path == "[heap]") return "heap"
			if (address in task_stack || path ~ /^\[stack/) return "stacks"
			if (path == "" || path ~ /^\[/) return "anonymous-runtime"
			return "named-file"
		}
		function flush( metric, bucket) {
			if (address == "") return
			bucket = classify(address, path, permissions)
			printf "ajo-footprint-maps/v1\t%s\t%s\t%s", address, permissions, path >> mappings
			for (metric_index = 1; metric_index <= metric_count; metric_index++) {
				metric = metrics[metric_index]
				printf "\t%d", current[metric] + 0 >> mappings
				total[bucket SUBSEP metric] += current[metric] + 0
			}
			printf "\n" >> mappings
			clear_map()
		}
		BEGIN {
			metric_count = split("Rss Pss Private_Clean Private_Dirty Shared_Clean Shared_Dirty Anonymous AnonHugePages Swap", metrics, " ")
			bucket_count = split("ajo-text ajo-data heap anonymous-runtime stacks named-file", buckets, " ")
			while ((getline range < stack_ranges) > 0) task_stack[range] = 1
			close(stack_ranges)
			printf "ajo-footprint-maps/v1\taddress\tperms\tpath\tRss\tPss\tPrivate_Clean\tPrivate_Dirty\tShared_Clean\tShared_Dirty\tAnonymous\tAnonHugePages\tSwap\n" > mappings
		}
		/^[0-9a-f]+-[0-9a-f]+ / {
			flush()
			address = $1
			permissions = $2
			path = NF >= 6 ? substr($0, index($0, $6)) : ""
			next
		}
		$1 ~ /^(Rss|Pss|Private_Clean|Private_Dirty|Shared_Clean|Shared_Dirty|Anonymous|AnonHugePages|Swap):$/ {
			metric = $1
			sub(/:$/, "", metric)
			current[metric] = $2
		}
		END {
			flush()
			printf "ajo-footprint-groups/v1\tbucket\tmetric\tkib\n" > groups
			for (bucket_index = 1; bucket_index <= bucket_count; bucket_index++)
				for (metric_index = 1; metric_index <= metric_count; metric_index++) {
					bucket = buckets[bucket_index]
					metric = metrics[metric_index]
					printf "ajo-footprint-groups/v1\t%s\t%s\t%d\n", bucket, metric, total[bucket SUBSEP metric] + 0 >> groups
				}
		}
	' "$smaps"
}

reconcile() {
	groups=$1
	rollup=$2
	awk '
		NR == FNR {
			if (FNR > 1) total[$3] += $4
			next
		}
		$1 ~ /^(Rss|Pss|Private_Clean|Private_Dirty|Shared_Clean|Shared_Dirty|Anonymous|AnonHugePages|Swap):$/ {
			metric = $1
			sub(/:$/, "", metric)
			expected[metric] = $2
		}
		END {
			failed = 0
			for (metric in expected) if (total[metric] != expected[metric]) {
				printf "[ajo] [error] unreconciled %s: smaps=%d rollup=%d\n", metric, total[metric], expected[metric] > "/dev/stderr"
				failed = 1
			}
			exit failed
		}
	' "$groups" "$rollup" || fatal 'smaps attribution did not reconcile'
}

capture() {
	run=$1
	checkpoint=$2
	directory="$TEMP/run-$run/$checkpoint"
	[ -r "/proc/$SERVER_PID/smaps_rollup" ] || fatal "server exited before $checkpoint capture"
	mkdir -p "$directory/tasks"
	cp "/proc/$SERVER_PID/smaps_rollup" "$directory/smaps_rollup"
	cp "/proc/$SERVER_PID/smaps" "$directory/smaps"
	cp "/proc/$SERVER_PID/status" "$directory/status"
	cp "/proc/$SERVER_PID/statm" "$directory/statm"
	: > "$directory/stack-ranges.tsv"
	task_count=0
	for status in /proc/$SERVER_PID/task/[0-9]*/status; do
		[ -f "$status" ] || continue
		tid=$(basename "$(dirname "$status")")
		cp "$status" "$directory/tasks/$tid.status"
		cp "/proc/$SERVER_PID/task/$tid/maps" "$directory/tasks/$tid.maps"
		awk '$NF == "[stack]" { print $1 }' "$directory/tasks/$tid.maps" \
			>> "$directory/stack-ranges.tsv"
		task_count=$((task_count + 1))
	done
	sort -u "$directory/stack-ranges.tsv" -o "$directory/stack-ranges.tsv"
	fd_count=0
	for descriptor in /proc/$SERVER_PID/fd/*; do
		[ -e "$descriptor" ] || [ -L "$descriptor" ] || continue
		fd_count=$((fd_count + 1))
	done
	attribute_maps "$directory/smaps" "$directory/groups.tsv" \
		"$directory/mappings.tsv" "$directory/stack-ranges.tsv"
	reconcile "$directory/groups.tsv" "$directory/smaps_rollup"
	append "$run" "$checkpoint" count tasks "$task_count" count
	append "$run" "$checkpoint" count open-fds "$fd_count" count
	while read -r schema bucket metric value; do
		[ "$schema" = ajo-footprint-groups/v1 ] || fatal 'invalid attribution row schema'
		[ "$bucket" = bucket ] && continue
		append "$run" "$checkpoint" absolute "$bucket.$metric" "$value" KiB
	done < "$directory/groups.tsv"
}

write_deltas() {
	run=$1
	ready="$TEMP/run-$run/ready/groups.tsv"
	for checkpoint in first-ssr fifty-ssr idle-settle; do
		current="$TEMP/run-$run/$checkpoint/groups.tsv"
		awk -F '\t' -v artifact="$NAME" -v run="$run" -v checkpoint="$checkpoint" '
			NR == FNR { if (FNR > 1) baseline[$2 SUBSEP $3] = $4; next }
			FNR > 1 {
				key = $2 SUBSEP $3
				printf "ajo-footprint/v1\t%s\t%s\t%s\tdelta\t%s.%s\t%d\tKiB\n", artifact, run, checkpoint, $2, $3, $4 - baseline[key]
			}
		' "$ready" "$current" >> "$REPORT"
	done
}

BASE="http://127.0.0.1:$PORT"
RUN=1
while [ "$RUN" -le "$RUNS" ]; do
	RUN_DIR="$TEMP/run-$RUN"
	mkdir -p "$RUN_DIR"
	if [ -n "$DATA_PARENT" ]; then DATA="$DATA_PARENT/$NAME-run-$RUN"
	else DATA="$RUN_DIR/data"
	fi
	[ ! -e "$DATA" ] || fatal "data directory already exists: $DATA"
	mkdir -p "$DATA"
	RUNTIME_HASH=$(sha256sum "$RUNTIME" | awk '{print $1}')
	MANIFEST_HASH=$(sha256sum "$ARTIFACT/manifest.json" | awk '{print $1}')
	SCAN_HASH=$(sha256sum "$ARTIFACT/scan.json" | awk '{print $1}')
	DESCRIPTOR_HASH=$(sha256sum "$DESCRIPTOR" | awk '{print $1}')
	append "$RUN" setup hash runtime-sha256 "$RUNTIME_HASH" sha256
	append "$RUN" setup hash manifest-sha256 "$MANIFEST_HASH" sha256
	append "$RUN" setup hash scan-sha256 "$SCAN_HASH" sha256
	append "$RUN" setup hash descriptor-sha256 "$DESCRIPTOR_HASH" sha256
	# busybox ash does not give $! the runtime's pid for backgrounded compound
	# subshells or prefix-assignment commands — it wraps them in one more fork,
	# so $! names a wrapper (observed off-by-one; the listen probe then watches
	# a zombie's empty fd table forever). The child writes its own $$, which
	# exec preserves, and that pidfile is the authority.
	SECRET="${APP_SECRET:-ajo-p6-footprint-test-only-secret-000000000000}"
	sh -c 'printf %s "$$" > "$2"
		export NODE_ENV=production HOST="$8"
		export PORT="$4" APP_URL="$5" APP_SECRET="$6" AJO_DATA="$7"
		env | sort > "$3"
		exec "$0" "$1"' \
		"$RUNTIME" "$ARTIFACT" "$RUN_DIR/server.pid" "$RUN_DIR/environment.txt" \
		"$PORT" "$BASE" "$SECRET" "$DATA" "$HOST_ADDRESS" > "$RUN_DIR/server.log" 2>&1 &
	SERVER_PID=$!
	pid_count=0
	while [ "$pid_count" -lt 100 ]; do
		[ -s "$RUN_DIR/server.pid" ] && break
		pid_count=$((pid_count + 1))
		sleep 0.05
	done
	[ -s "$RUN_DIR/server.pid" ] || fatal "server pidfile was not written in run $RUN"
	SERVER_PID=$(cat "$RUN_DIR/server.pid")
	# ash's fork wrapping is not deterministic, so the pidfile is a hint, not
	# the authority. The process is identified empirically: the one whose exe
	# is this runtime and whose environment carries this run's unique data dir.
	resolve_server_pid() {
		for process in /proc/[0-9]*; do
			[ "$(readlink "$process/exe" 2>/dev/null)" = "$RUNTIME" ] || continue
			if tr '\0' '\n' < "$process/environ" 2>/dev/null | grep -qx "AJO_DATA=$DATA"; then
				printf %s "${process#/proc/}"
				return 0
			fi
		done
		return 1
	}
	# Readiness = the HTTP surface answering (the probe every engine harness
	# uses); /proc/net/tcp parsing proved nondeterministic here. The pidfile
	# above still pins process identity for attribution, and port_listening
	# remains the pid-to-socket evidence check once the server is up.
	listening=0
	listen_count=0
	while [ "$listen_count" -lt 200 ]; do
		if curl --max-time 0.5 -sS -o /dev/null "$BASE$REQUEST_PATH" 2>/dev/null; then listening=1; break; fi
		kill -0 "$SERVER_PID" 2>/dev/null || break
		listen_count=$((listen_count + 1))
		sleep 0.05
	done
	if [ "$listening" -ne 1 ]; then
		sed -n '1,240p' "$RUN_DIR/server.log" >&2
		fatal "server did not listen in run $RUN"
	fi
	resolved=$(resolve_server_pid) && [ -n "$resolved" ] || fatal "cannot resolve the serving engine process in run $RUN"
	SERVER_PID="$resolved"
	printf %s "$SERVER_PID" > "$RUN_DIR/server.pid"
	port_listening || fatal "listen socket is not owned by the tracked server pid in run $RUN"
	append "$RUN" setup hash environment-sha256 \
		"$(sha256sum "$RUN_DIR/environment.txt" | awk '{print $1}')" sha256
	capture "$RUN" ready
	first_status=$(curl --max-time 5 -fsS -o "$RUN_DIR/first.body" -w '%{http_code}' "$BASE$REQUEST_PATH")
	append "$RUN" first-ssr response http-status "$first_status" code
	append "$RUN" first-ssr hash body-sha256 "$(sha256sum "$RUN_DIR/first.body" | awk '{print $1}')" sha256
	capture "$RUN" first-ssr
	: > "$RUN_DIR/fifty.responses.tsv"
	request=1
	while [ "$request" -le 50 ]; do
		status=$(curl --max-time 5 -fsS -o "$RUN_DIR/response.body" -w '%{http_code}' "$BASE$REQUEST_PATH")
		body_hash=$(sha256sum "$RUN_DIR/response.body" | awk '{print $1}')
		printf '%s\t%s\t%s\n' "$request" "$status" "$body_hash" >> "$RUN_DIR/fifty.responses.tsv"
		request=$((request + 1))
	done
	append "$RUN" fifty-ssr count requests 50 count
	capture "$RUN" fifty-ssr
	sleep "$IDLE_SECONDS"
	capture "$RUN" idle-settle
	write_deltas "$RUN"
	stop_server
	RUN=$((RUN + 1))
done

cp "$ARTIFACT/manifest.json" "$TEMP/manifest.json"
cp "$ARTIFACT/scan.json" "$TEMP/scan.json"
cp "$DESCRIPTOR" "$TEMP/descriptor.json"
mv "$TEMP" "$OUTPUT"
COMPLETE=1
printf '[ajo] footprint report: %s/report.tsv\n' "$OUTPUT"
