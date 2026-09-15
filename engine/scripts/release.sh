#!/bin/sh
# Package the built engine pair into one distributable tarball:
# ajo-engine (stripped), ajo-engine-compiler, pin, licenses, and checksums.
# Both binaries must embed the tree's current pin, so a stale build or a
# split compiler/engine pair refuses to package.
# Usage: sh scripts/release.sh (inside the prepared builder)
# Requires scripts/build.sh all (or compiler + engine) to have run.
set -eu
LC_ALL=C
REPO=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
WORK=/root/ajo
OUTPUT=${AJO_RELEASE_OUTPUT:-$REPO/dist}
fail() { echo "[ajo] [error] $1" >&2; exit 1; }

sh "$REPO/scripts/surface.test.sh"

PIN=$(sed -n 's/^#define AJO_ENGINE_PIN "\([^"]*\)".*$/\1/p' "$REPO/src/artifact.h")
[ -n "$PIN" ] || fail 'AJO_ENGINE_PIN not found in src/artifact.h'
for TOOL in ajo-engine-stripped ajo-engine-compiler; do
	[ -x "$WORK/bin/$TOOL" ] || fail "bin/$TOOL missing; run scripts/build.sh first"
	grep -aq "$PIN" "$WORK/bin/$TOOL" || fail "bin/$TOOL does not embed pin $PIN; rebuild before packaging"
done

NAME=ajo-engine-$PIN
STAGE=$(mktemp -d /tmp/ajo-release.XXXXXX)
trap 'rm -rf "$STAGE"' EXIT HUP INT TERM
mkdir "$STAGE/$NAME"
cp "$WORK/bin/ajo-engine-stripped" "$STAGE/$NAME/ajo-engine"
cp "$WORK/bin/ajo-engine-compiler" "$STAGE/$NAME/ajo-engine-compiler"
chmod 755 "$STAGE/$NAME/ajo-engine" "$STAGE/$NAME/ajo-engine-compiler"
printf '%s\n' "$PIN" > "$STAGE/$NAME/PIN"
cp "$REPO/LICENSE" "$REPO/THIRD_PARTY.md" "$STAGE/$NAME/"
cp -R "$REPO/licenses" "$STAGE/$NAME/licenses"
(cd "$STAGE/$NAME" && sha256sum ajo-engine ajo-engine-compiler PIN LICENSE THIRD_PARTY.md licenses/* > SHA256SUMS)
(cd "$STAGE/$NAME" && sha256sum -c SHA256SUMS > /dev/null) || fail 'checksums failed self-verification'

mkdir -p "$OUTPUT"
TARBALL=$OUTPUT/$NAME.tar.gz
(cd "$STAGE" && tar -czf "$TARBALL" "$NAME")
[ -s "$TARBALL" ] || fail 'tarball is empty'
echo "[ajo] release: $TARBALL"
sed 's/^/[ajo] release: /' "$STAGE/$NAME/SHA256SUMS"
