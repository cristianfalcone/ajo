#!/bin/sh
# Full regression: every suite, in order. Run after any build of the engine or compiler.
# Usage: scripts/regress.sh
set -eu
DIR=$(dirname "$0")
sh "$DIR/surface.test.sh"
for SUITE in smoke1.sh smoke2.sh pool.test.sh manifest.test.sh http.test.sh lifecycle.test.sh fs.test.sh ipc.test.sh sqlite.test.sh \
	crypto.test.sh argon2.test.sh verify.test.sh abort.test.sh url.test.sh fetch.test.sh intl.test.sh \
	rejection.test.sh; do
	sh "$DIR/$SUITE"
done
echo "[ajo] regression: all suites passed"
