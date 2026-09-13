#!/bin/sh
# The pin/surface pair: any change to the runtime:* module surface (a module
# or export added, removed or renamed in src/modules.h) must bump
# AJO_ENGINE_PIN in src/artifact.h and re-record the pair below. Without the
# bump, a compiler and an engine built from different surfaces diverge only
# at module-link time in production.
# Usage: sh scripts/surface.test.sh (inside the prepared builder)
set -eu
LC_ALL=C
REPO=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
fail() { echo "[ajo] [error] $1" >&2; exit 1; }

RECORDED_PIN='quickjs-ng-0.16.1-bc27'
RECORDED_SURFACE='49d157878354ba78d6b4edb5876fff05af0cafcb799f4992681b913175ca8e7d'

PIN=$(sed -n 's/^#define AJO_ENGINE_PIN "\([^"]*\)".*$/\1/p' "$REPO/src/artifact.h")
[ -n "$PIN" ] || fail 'AJO_ENGINE_PIN not found in src/artifact.h'

SURFACE_LIST=$(grep -E '^#define AJO_[A-Z0-9_]+_(MODULE|EXPORT) "' "$REPO/src/modules.h" \
	| sed 's/^#define \([A-Z0-9_]*\) "\([^"]*\)".*$/\1=\2/')
[ -n "$SURFACE_LIST" ] || fail 'no module/export definitions found in src/modules.h'
MODULES=$(printf '%s\n' "$SURFACE_LIST" | grep -c '_MODULE=') || true
[ "$MODULES" -ge 7 ] || fail "expected at least 7 runtime modules, found $MODULES"
SURFACE=$(printf '%s\n' "$SURFACE_LIST" | sha256sum | cut -d' ' -f1)
[ -n "$SURFACE" ] || fail 'surface hash is empty'

[ "$SURFACE" = "$RECORDED_SURFACE" ] || fail "runtime surface changed (hash $SURFACE): bump AJO_ENGINE_PIN in src/artifact.h, sync the consumer typings (ajo-kit runtime.d.ts), and re-record the pin/surface pair in scripts/surface.test.sh"
[ "$PIN" = "$RECORDED_PIN" ] || fail "engine pin changed to $PIN: re-record the pin/surface pair in scripts/surface.test.sh"
echo '[ajo] surface tests passed'
