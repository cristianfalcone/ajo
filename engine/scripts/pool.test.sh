#!/bin/sh
set -eu
LC_ALL=C
REPO=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
WORK=/root/ajo
[ -f "$WORK/build-noparser/libqjs.a" ] || {
	echo '[ajo] [error] parserless library missing; run scripts/build.sh all' >&2
	exit 1
}
cc -std=c11 -O2 -Wall -Wextra -Werror -I "$WORK/src" -I "$REPO/src" \
	"$REPO/tests/pool.c" "$REPO/src/pool.c" "$REPO/src/loop.c" \
	"$WORK/build-noparser/libqjs.a" -lm -lpthread -o "$WORK/pool-test"
"$WORK/pool-test"
