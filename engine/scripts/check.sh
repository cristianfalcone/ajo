#!/bin/sh
# Every verification gate, in order, after scripts/build.sh all inside the
# prepared builder. Each suite and gate also runs on its own.
set -eu
DIR=$(dirname "$0")
python3 "$DIR/../tests/builder.py"
python3 "$DIR/../tests/npm.py"
sh "$DIR/surface.test.sh"
for SUITE in fixtures pool manifest http lifecycle fs ipc sqlite crypto fetch rejection; do
	sh "$DIR/$SUITE.test.sh"
done
sh "$DIR/upstream.sh"
sh "$DIR/gate2a.sh"
echo "[ajo] check: all gates passed"
