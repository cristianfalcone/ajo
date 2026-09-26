#!/bin/sh
# Sourced by corpus.sh: smaps attribution of one serving artifact per run at
# the ready, first-SSR, fifty-SSR and idle-settle checkpoints. The caller sets
# RUNTIME, DATA_PARENT and APP_SECRET, defines fatal and stops the server in
# its exit trap.
SERVER_PID=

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

append() {
	printf 'ajo-footprint/v1\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
		"$NAME" "$1" "$2" "$3" "$4" "$5" "$6" >> "$REPORT"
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
	directory="$DIR/run-$run/$checkpoint"
	[ -r "/proc/$SERVER_PID/smaps_rollup" ] || fatal "server exited before $checkpoint capture"
	mkdir -p "$directory/tasks"
	cp "/proc/$SERVER_PID/smaps_rollup" "$directory/smaps_rollup"
	cp "/proc/$SERVER_PID/smaps" "$directory/smaps"
	cp "/proc/$SERVER_PID/status" "$directory/status"
	cp "/proc/$SERVER_PID/statm" "$directory/statm"
	: > "$directory/stack-ranges.tsv"
	task_count=0
	for status in "/proc/$SERVER_PID"/task/[0-9]*/status; do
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
	for descriptor in "/proc/$SERVER_PID"/fd/*; do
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
	ready="$DIR/run-$run/ready/groups.tsv"
	for checkpoint in first-ssr fifty-ssr idle-settle; do
		current="$DIR/run-$run/$checkpoint/groups.tsv"
		awk -F '\t' -v artifact="$NAME" -v run="$run" -v checkpoint="$checkpoint" '
			NR == FNR { if (FNR > 1) baseline[$2 SUBSEP $3] = $4; next }
			FNR > 1 {
				key = $2 SUBSEP $3
				printf "ajo-footprint/v1\t%s\t%s\t%s\tdelta\t%s.%s\t%d\tKiB\n", artifact, run, checkpoint, $2, $3, $4 - baseline[key]
			}
		' "$ready" "$current" >> "$REPORT"
	done
}

# footprint NAME ARTIFACT PORT DIR: three runs against GET /login, each with
# a fresh DATA_PARENT/NAME-run-N data directory; report.tsv lands in DIR.
footprint() {
	NAME=$1
	ARTIFACT=$2
	PORT=$3
	DIR=$4
	BASE="http://127.0.0.1:$PORT"
	mkdir -p "$DIR"
	REPORT="$DIR/report.tsv"
	printf 'ajo-footprint/v1\tartifact\trun\tcheckpoint\tkind\tkey\tvalue\tunit\n' > "$REPORT"
	RUN=1
	while [ "$RUN" -le 3 ]; do
		RUN_DIR="$DIR/run-$RUN"
		DATA="$DATA_PARENT/$NAME-run-$RUN"
		[ ! -e "$DATA" ] || fatal "data directory already exists: $DATA"
		mkdir -p "$RUN_DIR" "$DATA"
		# A backgrounded simple command keeps its pid through exec: $! is the engine.
		env NODE_ENV=production HOST=127.0.0.1 PORT="$PORT" APP_URL="$BASE" \
			APP_SECRET="$APP_SECRET" AJO_DATA="$DATA" \
			"$RUNTIME" "$ARTIFACT" > "$RUN_DIR/server.log" 2>&1 &
		SERVER_PID=$!
		listening=0
		listen_count=0
		while [ "$listen_count" -lt 200 ]; do
			if curl --max-time 0.5 -sS -o /dev/null "$BASE/login" 2>/dev/null; then listening=1; break; fi
			kill -0 "$SERVER_PID" 2>/dev/null || break
			listen_count=$((listen_count + 1))
			sleep 0.05
		done
		if [ "$listening" -ne 1 ]; then
			sed -n '1,240p' "$RUN_DIR/server.log" >&2
			fatal "$NAME did not listen in run $RUN"
		fi
		[ "$(readlink "/proc/$SERVER_PID/exe")" = "$RUNTIME" ] ||
			fatal "$NAME run $RUN is not served by the measured runtime"
		capture "$RUN" ready
		first_status=$(curl --max-time 5 -fsS -o /dev/null -w '%{http_code}' "$BASE/login") ||
			fatal "$NAME first SSR failed in run $RUN"
		append "$RUN" first-ssr response http-status "$first_status" code
		capture "$RUN" first-ssr
		request=1
		while [ "$request" -le 50 ]; do
			curl --max-time 5 -fsS -o /dev/null "$BASE/login" ||
				fatal "$NAME SSR request $request failed in run $RUN"
			request=$((request + 1))
		done
		append "$RUN" fifty-ssr count requests 50 count
		capture "$RUN" fifty-ssr
		sleep 2
		capture "$RUN" idle-settle
		write_deltas "$RUN"
		stop_server
		RUN=$((RUN + 1))
	done
}
