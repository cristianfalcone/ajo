#!/bin/sh
# Build the vendor engine in the canonical builder (ajo-builder WSL distro).
# Usage: scripts/build.sh [release|static|ajoc|ajo|test262|all]
# Copies vendor + patches to the builder's native fs, applies the patch stack,
# then builds the requested profile(s). Outputs stay in /root/ajo.
set -eu
LC_ALL=C
REPO=/work/ajo-js
WORK=/root/ajo
PROFILE="${1:-all}"
case "$PROFILE" in
	release|static|ajoc|ajo|test262|all) ;;
	*) echo "[ajo] [error] unknown build profile: $PROFILE" >&2; exit 1 ;;
esac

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

mkdir -p "$WORK/bin"

if [ "$PROFILE" = release ] || [ "$PROFILE" = ajoc ] || \
	[ "$PROFILE" = ajo ] || [ "$PROFILE" = test262 ] || \
	[ "$PROFILE" = all ]; then
	echo "[ajo] building release"
	cmake -B "$WORK/build-release" -G Ninja -DCMAKE_BUILD_TYPE=Release \
		-DQJS_BUILD_EXAMPLES=OFF > "$WORK/build-release.log" 2>&1
	cmake --build "$WORK/build-release" -j"$(nproc)" >> "$WORK/build-release.log" 2>&1
	echo "[ajo] release: $WORK/build-release/qjs ($(stat -c %s "$WORK/build-release/qjs") bytes)"
fi

if [ "$PROFILE" = ajoc ] || [ "$PROFILE" = all ]; then
	echo "[ajo] building ajoc"
	cc -std=c11 -O3 -DNDEBUG -Wall -Wextra -Werror -fvisibility=hidden \
		-I "$WORK/src" "$REPO/tools/ajoc.c" "$REPO/host/sha256.c" \
		"$WORK/build-release/libqjs.a" \
		"$WORK/build-release/libqjs-libc.a" -lm -lpthread \
		-o "$WORK/bin/ajoc"
	echo "[ajo] ajoc: $WORK/bin/ajoc ($(stat -c %s "$WORK/bin/ajoc") bytes)"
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

if [ "$PROFILE" = ajo ] || [ "$PROFILE" = all ]; then
	echo "[ajo] compiling runtime prelude"
	mkdir -p "$WORK/gen"
	cc -std=c11 -O3 -DNDEBUG -Wall -Wextra -Werror -fvisibility=hidden \
		-I "$WORK/src" "$REPO/tools/ajo-precompile.c" \
		"$WORK/build-release/libqjs.a" "$WORK/build-release/libqjs-libc.a" \
		-lm -lpthread -o "$WORK/bin/ajo-precompile"
	"$WORK/bin/ajo-precompile" "$REPO/runtime/prelude.js" \
		"$WORK/gen/prelude.c"
fi

if [ "$PROFILE" = ajo ] || [ "$PROFILE" = test262 ] || \
	[ "$PROFILE" = all ]; then
	echo "[ajo] building parserless library (MinSizeRel + LTO)"
	cmake -B "$WORK/build-noparser" -G Ninja -DCMAKE_BUILD_TYPE=MinSizeRel \
		-DQJS_BUILD_CLI_STATIC=ON -DCMAKE_INTERPROCEDURAL_OPTIMIZATION=ON \
		-DQJS_DISABLE_PARSER=ON -DQJS_BUILD_EXAMPLES=OFF \
		> "$WORK/build-noparser.log" 2>&1
	cmake --build "$WORK/build-noparser" --target qjs -j"$(nproc)" \
		>> "$WORK/build-noparser.log" 2>&1
fi

if [ "$PROFILE" = ajo ] || [ "$PROFILE" = all ]; then
	echo "[ajo] building ajo"
	cc -std=c11 -Os -w -ffunction-sections -fdata-sections -fvisibility=hidden -c "$REPO/vendor/tweetnacl/tweetnacl.c" -o "$WORK/build-noparser/tweetnacl.o"
	cc -std=c11 -Os -DNDEBUG -Wall -Wextra -Werror -flto -ffunction-sections \
		-fdata-sections -fvisibility=hidden -I "$WORK/src" "$REPO/host/ajo.c" "$REPO/host/loop.c" "$REPO/host/pool.c" "$REPO/host/http.c" "$REPO/host/net.c" "$REPO/host/static.c" "$REPO/host/app.c" "$REPO/host/fs.c" "$REPO/host/ipc.c" "$REPO/host/sqlite.c" "$REPO/host/crypto.c" "$REPO/host/sha256.c" "$REPO/host/argon2.c" "$REPO/host/verify.c" "$REPO/host/ed25519.c" "$WORK/gen/prelude.c" \
		"$WORK/build-noparser/tweetnacl.o" "$WORK/build-noparser/libqjs.a" \
		-Wl,--gc-sections -Wl,-Map,"$WORK/bin/ajo.map" -static-pie \
		-lsqlite3 -largon2 -lmbedtls -lmbedx509 -lmbedcrypto -lm -lpthread -o "$WORK/bin/ajo"
	cp "$WORK/bin/ajo" "$WORK/bin/ajo-stripped"
	strip "$WORK/bin/ajo-stripped"
	echo "[ajo] ajo stripped: $WORK/bin/ajo-stripped ($(stat -c %s "$WORK/bin/ajo-stripped") bytes)"
fi

if [ "$PROFILE" = test262 ] || [ "$PROFILE" = all ]; then
	echo "[ajo] building Gate 2A test262 tools"
	cc -std=c11 -O2 -DNDEBUG -Wall -Wextra -Werror -fvisibility=hidden \
		-I "$WORK/src" -I "$REPO/tools" \
		"$REPO/tools/test262-compile.c" "$REPO/host/sha256.c" \
		"$WORK/build-release/libqjs.a" \
		"$WORK/build-release/libqjs-libc.a" -lm -lpthread \
		-o "$WORK/bin/ajo-test262-compile"
	cc -std=c11 -O2 -DNDEBUG -Wall -Wextra -Werror -fvisibility=hidden \
		-I "$WORK/src" -I "$REPO/tools" \
		"$REPO/tools/test262-run.c" "$REPO/host/sha256.c" \
		"$WORK/build-noparser/libqjs.a" \
		"$WORK/build-noparser/libqjs-libc.a" -lm -lpthread \
		-o "$WORK/bin/ajo-test262-run"
fi

echo "[ajo] build done"
