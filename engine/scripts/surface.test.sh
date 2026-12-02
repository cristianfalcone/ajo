#!/bin/sh
# The pin/surface pair: any change to the runtime:* module surface (a module
# or export added, removed or renamed in the AJO_RUNTIME_MODULES registry of
# src/modules.h) must bump
# AJO_ENGINE_PIN in src/artifact.h and re-record the pair below. Without the
# bump, a compiler and an engine built from different surfaces diverge only
# at module-link time in production.
# Usage: sh scripts/surface.test.sh (inside the prepared builder)
set -eu
LC_ALL=C
REPO=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
fail() { echo "[ajo] [error] $1" >&2; exit 1; }

RECORDED_PIN='quickjs-ng-0.16.1-bc27-2'
RECORDED_SURFACE='6f75718ee9cd87c5979a819ec9b108b812a77ed5cc024ebd458b4c4b9f32db57'

PIN=$(sed -n 's/^#define AJO_ENGINE_PIN "\([^"]*\)".*$/\1/p' "$REPO/src/artifact.h")
[ -n "$PIN" ] || fail 'AJO_ENGINE_PIN not found in src/artifact.h'

# The registry literals in order, each module name marked by its X( prefix.
SURFACE_LIST=$(sed -n '/^#define AJO_RUNTIME_MODULES(X)/,/[^\\]$/p' "$REPO/src/modules.h" \
	| grep -oE 'X\("[^"]+"|"[^"]+"')
[ -n "$SURFACE_LIST" ] || fail 'no runtime module registry found in src/modules.h'
SURFACE=$(printf '%s\n' "$SURFACE_LIST" | sha256sum | cut -d' ' -f1)

[ "$SURFACE" = "$RECORDED_SURFACE" ] || fail "runtime surface changed (hash $SURFACE): bump AJO_ENGINE_PIN in src/artifact.h, sync the consumer typings (ajo-kit runtime.d.ts), and re-record the pin/surface pair in scripts/surface.test.sh"
[ "$PIN" = "$RECORDED_PIN" ] || fail "engine pin changed to $PIN: re-record the pin/surface pair in scripts/surface.test.sh"
echo '[ajo] surface tests passed'
