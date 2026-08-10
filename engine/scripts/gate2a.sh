#!/bin/sh
# Gate 2A: zero-nonpass test262 executions on the parserless ajo profile.
# Usage: scripts/build.sh test262 && scripts/gate2a.sh
set -eu
LC_ALL=C
export LC_ALL

REPO=/work/ajo-js
WORK=/root/ajo
TEST262=/root/test262
MANIFEST=$REPO/scripts/test262.should-pass.tsv
EXCLUSIONS=$REPO/scripts/test262.exclusions.tsv
COMPILER=$WORK/bin/ajo-engine-test262-compile
RUNNER=$WORK/bin/ajo-engine-test262-run
CACHE_ROOT=$WORK/test262a-cache
FINGERPRINT_INPUT=$WORK/gate2a-fingerprint.$$
ROW_OUTPUT=$WORK/gate2a-row.$$
EXPECTED_ROWS=$WORK/gate2a-expected.$$
STAGED_ROWS=$WORK/gate2a-staged.$$
LOG=$WORK/gate2a.log

fatal() {
	printf '[ajo] [error] gate2a: %s\n' "$1" >&2
	exit 1
}

cleanup() {
	cleanup_status=$?
	trap - 0 1 2 15
	rm -f "$FINGERPRINT_INPUT" "$ROW_OUTPUT" "$EXPECTED_ROWS" "$STAGED_ROWS"
	exit "$cleanup_status"
}
trap cleanup 0
trap 'exit 129' 1
trap 'exit 130' 2
trap 'exit 143' 15

[ -x "$COMPILER" ] || fatal 'compiler is missing; run scripts/build.sh test262'
[ -x "$RUNNER" ] || fatal 'runner is missing; run scripts/build.sh test262'
[ -f "$MANIFEST" ] || fatal 'SHOULD-pass manifest is missing'
[ -f "$EXCLUSIONS" ] || fatal 'exact exclusion ledger is missing'
[ -d "$TEST262/test" ] || fatal 'pinned test262 checkout is missing'

PIN=$(awk -F '\t' 'NR == 2 { print $8; exit }' "$MANIFEST")
[ -n "$PIN" ] || fatal 'manifest source pin is missing'
ACTUAL_PIN=$(git -C "$TEST262" rev-parse HEAD 2>/dev/null) ||
	fatal 'test262 checkout has no readable Git identity'
[ -n "$ACTUAL_PIN" ] || fatal 'test262 checkout Git identity is empty'
[ "$ACTUAL_PIN" = "$PIN" ] ||
	fatal "test262 pin mismatch: expected $PIN, got $ACTUAL_PIN"
DIRTY=$(git -C "$TEST262" status --porcelain --untracked-files=all 2>/dev/null) ||
	fatal 'cannot inspect test262 checkout state'
[ -z "$DIRTY" ] || fatal 'test262 checkout is dirty'

sh "$REPO/scripts/gate2a.test.sh"

{
	printf 'pin=%s\n' "$PIN"
	sha256sum "$MANIFEST" "$EXCLUSIONS" "$COMPILER" "$RUNNER"
} > "$FINGERPRINT_INPUT"
FINGERPRINT_LINE=$(sha256sum "$FINGERPRINT_INPUT")
FINGERPRINT=${FINGERPRINT_LINE%% *}
[ -n "$FINGERPRINT" ] || fatal 'cannot fingerprint Gate 2A inputs'
STAGE=$CACHE_ROOT/$FINGERPRINT
mkdir -p "$CACHE_ROOT"
if [ ! -e "$STAGE" ]; then
	"$COMPILER" --compile "$TEST262" "$MANIFEST" "$EXCLUSIONS" "$STAGE"
fi
[ -f "$STAGE/stage.tsv" ] || fatal "cached stage is incomplete: $STAGE"
awk -F '\t' 'NR > 1 { if (NF != 8) exit 2; print $2 "\t" $3 }' \
	"$MANIFEST" > "$EXPECTED_ROWS" || fatal 'manifest execution shape is invalid'
awk -F '\t' 'NR > 1 { if (NF != 4) exit 2; print $2 "\t" $3 }' \
	"$STAGE/stage.tsv" > "$STAGED_ROWS" || fatal 'stage execution shape is invalid'
cmp -s "$EXPECTED_ROWS" "$STAGED_ROWS" ||
	fatal 'stage executions do not exactly match the manifest'

: > "$LOG"
tab=$(printf '\t')
line=0
pass=0
fail=0
error=0
timed_out=0
while IFS="$tab" read -r schema path mode artifact extra; do
	[ -z "${extra:-}" ] || fatal "stage line $((line + 1)) has extra fields"
	line=$((line + 1))
	if [ "$line" -eq 1 ]; then
		[ "$schema" = ajo-test262-stage/v1 ] && [ "$path" = path ] &&
			[ "$mode" = mode ] && [ "$artifact" = artifact ] ||
			fatal 'stage header is invalid'
		continue
	fi
	[ "$schema" = ajo-test262-stage/v1 ] || fatal "stage line $line has wrong schema"
	[ -n "$path" ] && [ -n "$mode" ] && [ -n "$artifact" ] ||
		fatal "stage line $line has an empty field"
	case "$mode" in strict|module) ;; *) fatal "stage line $line has invalid mode" ;; esac
	case "$artifact" in
		????????????????????????????????????????????????????????????????.t262) ;;
		*) fatal "stage line $line has invalid artifact name" ;;
	esac
	set +e
	timeout -s KILL 10 "$RUNNER" "$STAGE/artifacts/$artifact" > "$ROW_OUTPUT" 2>&1
	run_status=$?
	set -e
	case "$run_status" in
	0)
		expected=$(printf 'PASS\t%s\t%s' "$path" "$mode")
		actual=$(cat "$ROW_OUTPUT")
		[ -n "$expected" ] && [ -n "$actual" ] || fatal 'runner result is empty'
		if [ "$actual" = "$expected" ]; then
			pass=$((pass + 1))
		else
			error=$((error + 1))
			printf 'ERROR\t%s\t%s\tinvalid runner result\n' "$path" "$mode" >> "$LOG"
			cat "$ROW_OUTPUT" >> "$LOG"
		fi
		;;
	1)
		fail=$((fail + 1))
		printf 'FAIL\t%s\t%s\n' "$path" "$mode" >> "$LOG"
		cat "$ROW_OUTPUT" >> "$LOG"
		;;
	124|137)
		timed_out=$((timed_out + 1))
		printf 'TIMEOUT\t%s\t%s\n' "$path" "$mode" >> "$LOG"
		cat "$ROW_OUTPUT" >> "$LOG"
		;;
	*)
		error=$((error + 1))
		printf 'ERROR\t%s\t%s\texit=%s\n' "$path" "$mode" "$run_status" >> "$LOG"
		cat "$ROW_OUTPUT" >> "$LOG"
		;;
	esac
done < "$STAGE/stage.tsv"

[ "$line" -gt 1 ] || fatal 'stage contains no executions'
total=$((line - 1))
accounted=$((pass + fail + error + timed_out))
[ -n "$total" ] && [ -n "$accounted" ] || fatal 'execution accounting is empty'
[ "$accounted" -eq "$total" ] ||
	fatal "execution accounting mismatch: $accounted/$total"
printf '[ajo] gate2a: PASS=%s FAIL=%s ERROR=%s TIMEOUT=%s TOTAL=%s\n' \
	"$pass" "$fail" "$error" "$timed_out" "$total"
if [ "$fail" -ne 0 ] || [ "$error" -ne 0 ] || [ "$timed_out" -ne 0 ]; then
	printf '[ajo] [error] gate2a FAIL; non-PASS rows in %s\n' "$LOG" >&2
	sed -n '1,40p' "$LOG" >&2
	exit 1
fi
printf '[ajo] gate2a PASS (zero non-PASS executions)\n'
