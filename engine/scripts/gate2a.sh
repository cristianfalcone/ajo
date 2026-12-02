#!/bin/sh
# Gate 2A: zero-nonpass test262 executions on the parserless ajo profile.
# Usage: scripts/build.sh test262 && scripts/gate2a.sh
set -eu
LC_ALL=C
export LC_ALL

REPO=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
WORK=/root/ajo
TEST262=/root/test262
MANIFEST=$REPO/scripts/test262.should-pass.tsv
EXCLUSIONS=$REPO/scripts/test262.exclusions.tsv
COMPILER=$WORK/bin/ajo-engine-test262-compile
RUNNER=$WORK/bin/ajo-engine-test262-run
CACHE_ROOT=$WORK/test262a-cache
LOG=$WORK/gate2a.log

fatal() {
	printf '[ajo] [error] gate2a: %s\n' "$1" >&2
	exit 1
}

[ -x "$COMPILER" ] || fatal 'compiler is missing; run scripts/build.sh test262'
[ -x "$RUNNER" ] || fatal 'runner is missing; run scripts/build.sh test262'
[ -f "$EXCLUSIONS" ] || fatal 'exact exclusion ledger is missing'
PIN=$(sh "$REPO/scripts/test262.sh" "$MANIFEST" "$TEST262")

sh "$REPO/scripts/test262.test.sh"
sh "$REPO/scripts/gate2a.test.sh"

TEMP=$(mktemp -d /tmp/ajo-gate2a.XXXXXX)
trap 'rm -rf "$TEMP"' EXIT HUP INT TERM

{
	printf 'pin=%s\n' "$PIN"
	sha256sum "$MANIFEST" "$EXCLUSIONS" "$COMPILER" "$RUNNER"
} > "$TEMP/inputs"
FINGERPRINT=$(sha256sum "$TEMP/inputs")
STAGE=$CACHE_ROOT/${FINGERPRINT%% *}
mkdir -p "$CACHE_ROOT"
if [ ! -e "$STAGE" ]; then
	"$COMPILER" --compile "$TEST262" "$MANIFEST" "$EXCLUSIONS" "$STAGE"
fi
# Exactly the admitted executions, in order, were staged.
awk -F '\t' 'NR > 1 { print $1 "\t" $2 }' "$MANIFEST" > "$TEMP/expected"
sed 1d "$STAGE/stage.tsv" > "$TEMP/rows"
awk -F '\t' '{ print $2 "\t" $3 }' "$TEMP/rows" > "$TEMP/staged"
cmp -s "$TEMP/expected" "$TEMP/staged" ||
	fatal 'stage executions do not exactly match the manifest'

: > "$LOG"
tab=$(printf '\t')
pass=0
fail=0
error=0
timed_out=0
while IFS="$tab" read -r _ path mode artifact; do
	set +e
	timeout -s KILL 10 "$RUNNER" "$STAGE/artifacts/$artifact" > "$TEMP/row" 2>&1
	run_status=$?
	set -e
	case "$run_status" in
	0)
		expected=$(printf 'PASS\t%s\t%s' "$path" "$mode")
		actual=$(cat "$TEMP/row")
		if [ "$actual" = "$expected" ]; then
			pass=$((pass + 1))
		else
			error=$((error + 1))
			printf 'ERROR\t%s\t%s\tinvalid runner result\n' "$path" "$mode" >> "$LOG"
			cat "$TEMP/row" >> "$LOG"
		fi
		;;
	1)
		fail=$((fail + 1))
		printf 'FAIL\t%s\t%s\n' "$path" "$mode" >> "$LOG"
		cat "$TEMP/row" >> "$LOG"
		;;
	124|137)
		timed_out=$((timed_out + 1))
		printf 'TIMEOUT\t%s\t%s\n' "$path" "$mode" >> "$LOG"
		cat "$TEMP/row" >> "$LOG"
		;;
	*)
		error=$((error + 1))
		printf 'ERROR\t%s\t%s\texit=%s\n' "$path" "$mode" "$run_status" >> "$LOG"
		cat "$TEMP/row" >> "$LOG"
		;;
	esac
done < "$TEMP/rows"

printf '[ajo] gate2a: PASS=%s FAIL=%s ERROR=%s TIMEOUT=%s TOTAL=%s\n' \
	"$pass" "$fail" "$error" "$timed_out" "$((pass + fail + error + timed_out))"
if [ "$fail" -ne 0 ] || [ "$error" -ne 0 ] || [ "$timed_out" -ne 0 ]; then
	printf '[ajo] [error] gate2a FAIL; non-PASS rows in %s\n' "$LOG" >&2
	sed -n '1,40p' "$LOG" >&2
	exit 1
fi
printf '[ajo] gate2a PASS (zero non-PASS executions)\n'
