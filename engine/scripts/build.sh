#!/bin/sh
# Build the vendor engine in the canonical builder (ajo-builder WSL distro).
# Usage (from Windows): wsl.exe -d ajo-builder -- sh /work/ajo-js/scripts/build.sh [release|static|all]
# Copies vendor + patches to the builder's native fs, applies the patch stack,
# then builds the requested profile(s). Outputs stay in /root/ajo.
set -eu
LC_ALL=C
REPO=/work/ajo-js
WORK=/root/ajo
PROFILE="${1:-all}"

echo "[ajo] syncing source to $WORK/src"
rm -rf "$WORK/src"
mkdir -p "$WORK/src"
cp -r "$REPO/vendor/quickjs/." "$WORK/src"

for p in "$REPO"/patches/*.patch; do
	[ -e "$p" ] || break
	echo "[ajo] applying $(basename "$p")"
	patch -d "$WORK/src" -p1 -s < "$p"
done

cd "$WORK/src"

if [ "$PROFILE" = release ] || [ "$PROFILE" = all ]; then
	echo "[ajo] building release"
	cmake -B "$WORK/build-release" -G Ninja -DCMAKE_BUILD_TYPE=Release \
		-DQJS_BUILD_EXAMPLES=OFF > "$WORK/build-release.log" 2>&1
	cmake --build "$WORK/build-release" -j"$(nproc)" >> "$WORK/build-release.log" 2>&1
	echo "[ajo] release: $WORK/build-release/qjs ($(stat -c %s "$WORK/build-release/qjs") bytes)"
fi

if [ "$PROFILE" = static ] || [ "$PROFILE" = all ]; then
	echo "[ajo] building static (MinSizeRel + LTO)"
	cmake -B "$WORK/build-static" -G Ninja -DCMAKE_BUILD_TYPE=MinSizeRel \
		-DQJS_BUILD_CLI_STATIC=ON -DCMAKE_INTERPROCEDURAL_OPTIMIZATION=ON \
		-DQJS_BUILD_EXAMPLES=OFF > "$WORK/build-static.log" 2>&1
	cmake --build "$WORK/build-static" -j"$(nproc)" >> "$WORK/build-static.log" 2>&1
	cp "$WORK/build-static/qjs" "$WORK/qjs-static-stripped"
	strip "$WORK/qjs-static-stripped"
	echo "[ajo] static stripped: $WORK/qjs-static-stripped ($(stat -c %s "$WORK/qjs-static-stripped") bytes)"
fi

echo "[ajo] build done"
