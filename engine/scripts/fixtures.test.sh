#!/bin/sh
# Every tests/fixtures/<subject>/<name>.js with a <name>.out: compiled and run
# with the variables in <name>.env, its stdout must equal <name>.out exactly.
. "$(dirname -- "$0")/harness.sh"
COUNT=0
for EXPECTED in "$REPO"/tests/fixtures/*/*.out; do
	[ -f "$EXPECTED" ] || fail 'no fixture expectations found'
	FIXTURE=${EXPECTED%.out}
	LABEL=${FIXTURE#"$REPO/tests/fixtures/"}
	ARTIFACT="$TEMP/$COUNT"
	VARIABLES=
	if [ -f "$FIXTURE.env" ]; then VARIABLES=$(cat "$FIXTURE.env"); fi
	"$COMPILER" "$FIXTURE.js" "$ARTIFACT" || fail "$LABEL compile failed"
	# shellcheck disable=SC2086 # one NAME=value word per variable
	if ! env $VARIABLES "$ENGINE" "$ARTIFACT" > "$ARTIFACT.out" 2> "$ARTIFACT.err"; then
		cat "$ARTIFACT.err" >&2
		fail "$LABEL run failed"
	fi
	expect_output "$EXPECTED" "$ARTIFACT.out" "$ARTIFACT.err" "$LABEL"
	COUNT=$((COUNT + 1))
done
echo "[ajo] $COUNT fixtures passed"
