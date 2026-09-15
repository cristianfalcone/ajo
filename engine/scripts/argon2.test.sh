#!/bin/sh
set -eu
LC_ALL=C
REPO=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
WORK=/root/ajo
printf '%s\n' \
	'1 true true true' \
	'2 true true' \
	'3 true true' \
	'4 true' \
	'5 true' | sh "$REPO/scripts/fixture.sh" "$WORK" "$REPO/tests/fixtures/p3/argon2.js" argon2
