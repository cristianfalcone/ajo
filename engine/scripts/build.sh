#!/bin/sh
# Build the vendor engine in the canonical Alpine 3.24.1 builder.
# Usage: scripts/build.sh [release|static|compiler|engine|test262|all]
# Copies vendor + patches to the builder's native fs, applies the patch stack,
# then builds the requested profile(s). Outputs stay in /root/ajo. `static` is
# the upstream static qjs for size comparison and is not part of `all`.
set -eu
LC_ALL=C
REPO=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
WORK=/root/ajo
PROFILE="${1:-all}"
case "$PROFILE" in
	release|static|compiler|engine|test262|all) ;;
	*) echo "[ajo] [error] unknown build profile: $PROFILE" >&2; exit 1 ;;
esac

echo "[ajo] syncing source to $WORK/src"
rm -rf "$WORK/src"
mkdir -p "$WORK/src"
cp -r "$REPO/vendor/quickjs/." "$WORK/src"

for p in "$REPO"/patches/*.patch; do
	[ -e "$p" ] || break
	echo "[ajo] applying $(basename "$p")"
	patch --batch --forward --fuzz=0 -d "$WORK/src" -p1 -s < "$p"
done

cd "$WORK/src"

mkdir -p "$WORK/bin"

if [ "$PROFILE" = release ] || [ "$PROFILE" = compiler ] || \
	[ "$PROFILE" = engine ] || [ "$PROFILE" = test262 ] || \
	[ "$PROFILE" = all ]; then
	echo "[ajo] building release"
	cmake -B "$WORK/build-release" -G Ninja -DCMAKE_BUILD_TYPE=Release \
		-DQJS_BUILD_EXAMPLES=OFF > "$WORK/build-release.log" 2>&1
	cmake --build "$WORK/build-release" -j"$(nproc)" >> "$WORK/build-release.log" 2>&1
	echo "[ajo] release: $WORK/build-release/qjs ($(stat -c %s "$WORK/build-release/qjs") bytes)"
fi

if [ "$PROFILE" = compiler ] || [ "$PROFILE" = all ]; then
	echo "[ajo] building compiler"
	cc -std=c11 -O3 -DNDEBUG -Wall -Wextra -Werror -fvisibility=hidden \
		-I "$WORK/src" "$REPO/src/compiler.c" "$REPO/src/sha256.c" \
		"$WORK/build-release/libqjs.a" \
		"$WORK/build-release/libqjs-libc.a" -lm -lpthread -static-pie \
		-Wl,-Map,"$WORK/bin/ajo-engine-compiler.map" -o "$WORK/bin/ajo-engine-compiler"
	echo "[ajo] compiler: $WORK/bin/ajo-engine-compiler ($(stat -c %s "$WORK/bin/ajo-engine-compiler") bytes)"
fi

if [ "$PROFILE" = static ]; then
	echo "[ajo] building static (MinSizeRel + LTO)"
	cmake -B "$WORK/build-static" -G Ninja -DCMAKE_BUILD_TYPE=MinSizeRel \
		-DQJS_BUILD_CLI_STATIC=ON -DCMAKE_INTERPROCEDURAL_OPTIMIZATION=ON \
		-DQJS_BUILD_EXAMPLES=OFF > "$WORK/build-static.log" 2>&1
	cmake --build "$WORK/build-static" -j"$(nproc)" >> "$WORK/build-static.log" 2>&1
	cp "$WORK/build-static/qjs" "$WORK/qjs-static-stripped"
	strip "$WORK/qjs-static-stripped"
	echo "[ajo] static stripped: $WORK/qjs-static-stripped ($(stat -c %s "$WORK/qjs-static-stripped") bytes)"
fi

if [ "$PROFILE" = engine ] || [ "$PROFILE" = all ]; then
	echo "[ajo] compiling runtime prelude"
	mkdir -p "$WORK/gen"
	cc -std=c11 -O3 -DNDEBUG -Wall -Wextra -Werror -fvisibility=hidden \
		-I "$WORK/src" "$REPO/src/precompiler.c" \
		"$WORK/build-release/libqjs.a" "$WORK/build-release/libqjs-libc.a" \
		-lm -lpthread -o "$WORK/bin/ajo-engine-precompiler"
	"$WORK/bin/ajo-engine-precompiler" "$REPO/runtime/prelude.js" \
		"$WORK/gen/prelude.c"
fi

if [ "$PROFILE" = engine ] || [ "$PROFILE" = test262 ] || \
	[ "$PROFILE" = all ]; then
	echo "[ajo] building parserless library (MinSizeRel + LTO)"
	cmake -B "$WORK/build-noparser" -G Ninja -DCMAKE_BUILD_TYPE=MinSizeRel \
		-DQJS_BUILD_CLI_STATIC=ON -DCMAKE_INTERPROCEDURAL_OPTIMIZATION=ON \
		-DQJS_DISABLE_PARSER=ON -DQJS_BUILD_EXAMPLES=OFF \
		> "$WORK/build-noparser.log" 2>&1
	cmake --build "$WORK/build-noparser" --target qjs -j"$(nproc)" \
		>> "$WORK/build-noparser.log" 2>&1
fi

if [ "$PROFILE" = engine ] || [ "$PROFILE" = all ]; then
	echo "[ajo] building engine"
	cc -std=c11 -Os -w -ffunction-sections -fdata-sections -fvisibility=hidden -c "$REPO/vendor/tweetnacl/tweetnacl.c" -o "$WORK/build-noparser/tweetnacl.o"
	cc -std=c11 -Os -DNDEBUG -Wall -Wextra -Werror -flto -ffunction-sections \
		-fdata-sections -fvisibility=hidden -I "$WORK/src" "$REPO/src/engine.c" "$REPO/src/loop.c" "$REPO/src/pool.c" "$REPO/src/http.c" "$REPO/src/net.c" "$REPO/src/static.c" "$REPO/src/app.c" "$REPO/src/fs.c" "$REPO/src/pages.c" "$REPO/src/ipc.c" "$REPO/src/sqlite.c" "$REPO/src/crypto.c" "$REPO/src/age.c" "$REPO/src/sha256.c" "$REPO/src/argon2.c" "$REPO/src/verify.c" "$REPO/src/ed25519.c" "$WORK/gen/prelude.c" \
		"$WORK/build-noparser/tweetnacl.o" "$WORK/build-noparser/libqjs.a" \
		-Wl,--gc-sections -Wl,-Map,"$WORK/bin/ajo-engine.map" -static-pie \
		-lsqlite3 -largon2 -lmbedtls -lmbedx509 -lmbedcrypto -lm -lpthread -o "$WORK/bin/ajo-engine"
	cp "$WORK/bin/ajo-engine" "$WORK/bin/ajo-engine-stripped"
	strip "$WORK/bin/ajo-engine-stripped"
	echo "[ajo] engine stripped: $WORK/bin/ajo-engine-stripped ($(stat -c %s "$WORK/bin/ajo-engine-stripped") bytes)"
fi

if [ "$PROFILE" = test262 ] || [ "$PROFILE" = all ]; then
	echo "[ajo] building Gate 2A test262 tools"
	cc -std=c11 -O2 -DNDEBUG -Wall -Wextra -Werror -fvisibility=hidden \
		-I "$WORK/src" -I "$REPO/src" \
		"$REPO/src/test262-compile.c" "$REPO/src/sha256.c" \
		"$WORK/build-release/libqjs.a" \
		"$WORK/build-release/libqjs-libc.a" -lm -lpthread \
		-o "$WORK/bin/ajo-engine-test262-compile"
	cc -std=c11 -O2 -DNDEBUG -Wall -Wextra -Werror -fvisibility=hidden \
		-I "$WORK/src" -I "$REPO/src" \
		"$REPO/src/test262-run.c" "$REPO/src/sha256.c" \
		"$WORK/build-noparser/libqjs.a" \
		"$WORK/build-noparser/libqjs-libc.a" -lm -lpthread \
		-o "$WORK/bin/ajo-engine-test262-run"
fi

echo "[ajo] build done"
