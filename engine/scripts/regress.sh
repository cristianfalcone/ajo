#!/bin/sh
# Full regression: every suite, in order. Run after any build of the engine or compiler.
# Usage: scripts/regress.sh
set -eu
DIR=$(dirname "$0")
sh "$DIR/surface.test.sh"
for SUITE in fixtures pool manifest http lifecycle fs ipc sqlite crypto fetch rejection; do
	sh "$DIR/$SUITE.test.sh"
done
echo "[ajo] regression: all suites passed"
