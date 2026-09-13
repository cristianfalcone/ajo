#!/bin/sh
# Self-tests for Gate 2A metadata, compilation, execution and isolation.
set -eu
LC_ALL=C
export LC_ALL

REPO=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
WORK=/root/ajo
COMPILER=$WORK/bin/ajo-engine-test262-compile
RUNNER=$WORK/bin/ajo-engine-test262-run
TEST262=/root/test262
TEMP=$WORK/gate2a-selftest.$$

fatal() {
	printf '[ajo] [error] gate2a self-test: %s\n' "$1" >&2
	exit 1
}

[ -x "$COMPILER" ] || fatal 'compiler is missing; run scripts/build.sh test262'
[ -x "$RUNNER" ] || fatal 'runner is missing; run scripts/build.sh test262'
[ -d "$TEST262/harness" ] || fatal 'pinned test262 harness is missing'
[ ! -e "$TEMP" ] || fatal 'temporary directory already exists'
mkdir -p "$TEMP/root"

cleanup() {
	cleanup_status=$?
	trap - 0 1 2 15
	rm -rf "$TEMP"
	exit "$cleanup_status"
}
trap cleanup 0
trap 'exit 129' 1
trap 'exit 130' 2
trap 'exit 143' 15

cp -r "$TEST262/harness" "$TEMP/root/harness"
cp -r "$REPO/tests/test262/test" "$TEMP/root/test"

"$COMPILER" --compile "$TEMP/root" "$REPO/tests/test262/manifest.tsv" \
	"$REPO/tests/test262/exclusions.tsv" "$TEMP/stage"

tab=$(printf '\t')
count=0
while IFS="$tab" read -r schema path mode artifact extra; do
	[ -z "${extra:-}" ] || fatal 'stage row has extra fields'
	if [ "$count" -eq 0 ]; then
		[ "$schema$tab$path$tab$mode$tab$artifact" = \
			'ajo-test262-stage/v1	path	mode	artifact' ] || fatal 'stage header mismatch'
	else
		[ "$schema" = ajo-test262-stage/v1 ] || fatal 'stage schema mismatch'
		set +e
		timeout -s KILL 1 "$RUNNER" "$TEMP/stage/artifacts/$artifact" \
			> "$TEMP/run.out" 2>&1
		run_status=$?
		set -e
		if [ "$path" = test/hang.js ]; then
			[ "$run_status" -eq 137 ] || [ "$run_status" -eq 124 ] ||
				fatal "timeout fixture returned $run_status"
		else
			[ "$run_status" -eq 0 ] || {
				cat "$TEMP/run.out" >&2
				fatal "$path ($mode) did not pass"
			}
		fi
	fi
	count=$((count + 1))
done < "$TEMP/stage/stage.tsv"
[ "$count" -eq 8 ] || fatal "stage accounted $((count - 1)) executions, expected 7"

"$COMPILER" --check-negative "$TEMP/root" test/parse-negative.js
"$COMPILER" --check-negative "$TEMP/root" test/resolution-negative.js

set +e
timeout -s KILL 1 "$RUNNER" --self-crash > "$TEMP/crash.out" 2>&1
crash_status=$?
set -e
[ "$crash_status" -gt 128 ] || fatal "crash fixture returned $crash_status"
first_artifact=$(sed -n '2s/.*	//p' "$TEMP/stage/stage.tsv")
cc -std=c11 -O2 -Wall -Wextra -Werror -I "$WORK/src" -I "$REPO/src" \
	"$REPO/src/test262-run.c" "$REPO/src/sha256.c" "$REPO/tests/test262/calloc-fail.c" \
	"$WORK/build-noparser/libqjs.a" "$WORK/build-noparser/libqjs-libc.a" \
	-Wl,--wrap=calloc -lm -lpthread -o "$TEMP/allocation-fail-runner"
python3 "$REPO/tests/test262/artifact.py" "$RUNNER" \
	"$TEMP/stage/artifacts/$first_artifact" "$TEMP/allocation-fail-runner"
"$RUNNER" "$TEMP/stage/artifacts/$first_artifact" > "$TEMP/after-crash.out" 2>&1 ||
	fatal 'runner did not remain isolated after a crashing child'

cp "$REPO/tests/test262/manifest.tsv" "$TEMP/duplicate.tsv"
tail -n 1 "$REPO/tests/test262/manifest.tsv" >> "$TEMP/duplicate.tsv"
if "$COMPILER" --compile "$TEMP/root" "$TEMP/duplicate.tsv" \
	"$REPO/tests/test262/exclusions.tsv" "$TEMP/duplicate-stage" \
	> "$TEMP/duplicate.out" 2>&1; then
	fatal 'duplicate manifest execution was admitted'
fi
grep -F 'duplicate manifest execution' "$TEMP/duplicate.out" > /dev/null ||
	fatal 'duplicate rejection named the wrong reason'

sed 's@test/strict.js@test/missing.js@' "$REPO/tests/test262/manifest.tsv" \
	> "$TEMP/missing.tsv"
if "$COMPILER" --compile "$TEMP/root" "$TEMP/missing.tsv" \
	"$REPO/tests/test262/exclusions.tsv" "$TEMP/missing-stage" \
	> "$TEMP/missing.out" 2>&1; then
	fatal 'missing manifest test was admitted'
fi
grep -F 'manifest test is missing: test/missing.js' "$TEMP/missing.out" > /dev/null ||
	fatal 'missing-test rejection named the wrong reason'

cp "$REPO/tests/test262/exclusions.tsv" "$TEMP/excluded.tsv"
printf '%s\n' 'ajo-test262-exclusions/v1	feature	Promise	Exact feature conflict	P6.4	When removed' \
	>> "$TEMP/excluded.tsv"
if "$COMPILER" --compile "$TEMP/root" "$REPO/tests/test262/manifest.tsv" \
	"$TEMP/excluded.tsv" "$TEMP/excluded-stage" > "$TEMP/excluded.out" 2>&1; then
	fatal 'exact feature exclusion was admitted'
fi
grep -F 'manifest admits excluded feature Promise through test/async.js' \
	"$TEMP/excluded.out" > /dev/null ||
	fatal 'feature-exclusion rejection named the wrong reason'

cp "$REPO/tests/test262/exclusions.tsv" "$TEMP/exact.tsv"
printf '%s\n' 'ajo-test262-exclusions/v1	feature	Prom	Substring must not match	P6.4	Never' \
	>> "$TEMP/exact.tsv"
"$COMPILER" --compile "$TEMP/root" "$REPO/tests/test262/manifest.tsv" \
	"$TEMP/exact.tsv" "$TEMP/exact-stage" > /dev/null

printf '[ajo] gate2a self-test PASS (mode/include/async/module/dynamic-import/negative/timeout/crash/accounting/exclusions)\n'
