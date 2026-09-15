#!/bin/sh
set -eu
LC_ALL=C
REPO=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
WORK=/root/ajo
printf '%s\n' \
	'1 true' \
	'2 true true true true true' \
	'3 true' \
	'4 true true' \
	'5 true true' \
	'6 true true true' | sh "$REPO/scripts/fixture.sh" "$WORK" "$REPO/tests/fixtures/p3/abort.js" abort
