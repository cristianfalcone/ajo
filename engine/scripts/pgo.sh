#!/bin/sh
# Build, train, and guard a Clang PGO candidate for the parserless ajo profile.
set -eu
# No noglob: profile discovery and the reused footprint harness need globs.
LC_ALL=C
export LC_ALL

REPO=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
WORK=/root/ajo
PGO_ROOT=$WORK/pgo
BIN=$WORK/bin
DEMO_DESCRIPTOR=${AJO_DEMO_DESCRIPTOR:-$REPO/../ajo-kit/packages/demo/.ajo/compiler.json}
ADMIN_DESCRIPTOR=${AJO_ADMIN_DESCRIPTOR:-$REPO/../ajo-server/packages/admin/.ajo/compiler.json}
ADMIN_TESTS=${AJO_ADMIN_TESTS:-$REPO/../ajo-server/packages/admin/tests/engine}
ADMIN_FIXTURES=$ADMIN_TESTS/fixtures
BACKUP_DESCRIPTOR=${AJO_BACKUP_DESCRIPTOR:-$REPO/../ajo-server/packages/admin/runtime/backup.descriptor.json}
BACKUP_INSPECT_DESCRIPTOR=$ADMIN_TESTS/backup-inspect.descriptor.json
. "$REPO/scripts/p6-world.sh"
CC=clang
AR=llvm-ar
RANLIB=llvm-ranlib
PROFDATA=llvm-profdata
RUN=
WORLD_CREATED=0
STAGED=0
COMPLETE=0

fatal() {
	printf '[ajo] [error] pgo: %s\n' "$1" >&2
	exit 1
}

restore_staged() {
	[ "$STAGED" -eq 1 ] || return 0
	for name in ajo-engine ajo-engine-compiler ajo-engine-test262-compile ajo-engine-test262-run; do
		target=$BIN/$name
		rm -f "$target"
		if [ -f "$RUN/saved/$name" ]; then mv "$RUN/saved/$name" "$target"; fi
	done
	for name in admin-artifact admin-session-artifact admin-backup-artifact admin-backup-inspect-artifact; do
		target=$WORK/$name
		rm -rf "$target"
		if [ -d "$RUN/saved/$name" ]; then mv "$RUN/saved/$name" "$target"; fi
	done
	STAGED=0
}

remove_world() {
	[ "$WORLD_CREATED" -eq 1 ] || return 0
	p6_admin_world_remove
	WORLD_CREATED=0
}

cleanup() {
	cleanup_status=$?
	trap - 0 1 2 15
	set +e
	remove_world
	restore_staged
	if [ "$COMPLETE" -ne 1 ] && [ -n "$RUN" ]; then
		printf '[ajo] [error] pgo run rejected; evidence kept at %s\n' "$RUN" >&2
	fi
	exit "$cleanup_status"
}
trap cleanup 0
trap 'exit 129' 1
trap 'exit 130' 2
trap 'exit 143' 15

[ "$#" -eq 0 ] || fatal 'usage: scripts/pgo.sh'
[ "$(cat /etc/alpine-release 2>/dev/null)" = 3.24.1 ] ||
	fatal 'requires the Alpine 3.24.1 ajo-builder'
[ ! -e /ajo ] || fatal '/ajo already exists; refusing to replace its contents'
[ -f "$DEMO_DESCRIPTOR" ] || fatal 'demo staging descriptor is missing'
[ -f "$ADMIN_DESCRIPTOR" ] || fatal 'admin staging descriptor is missing'
[ -f "$BACKUP_DESCRIPTOR" ] || fatal 'admin backup descriptor is missing'
[ -f "$BACKUP_INSPECT_DESCRIPTOR" ] || fatal 'admin backup inspector descriptor is missing'
[ -d "$ADMIN_FIXTURES" ] || fatal 'admin engine fixtures are missing'
[ -d /root/test262/test ] || fatal 'pinned /root/test262 checkout is missing'
for tool in "$CC" cmake ninja patch strip curl sha256sum awk sed sort find stat; do
	command -v "$tool" >/dev/null 2>&1 || fatal "$tool is required"
done
for tool in "$AR" "$RANLIB" "$PROFDATA"; do
	command -v "$tool" >/dev/null 2>&1 ||
		fatal "$tool is missing; install the matching LLVM tools with: apk add llvm"
done
# CMake resolves bare -DCMAKE_AR names relative to the working directory;
# pass absolute tool paths so the caller's cwd cannot poison the build.
CC=$(command -v "$CC")
AR=$(command -v "$AR")
RANLIB=$(command -v "$RANLIB")
PROFDATA=$(command -v "$PROFDATA")

# llvm-profdata prints its version on the second line ("LLVM version N"),
# clang on the first; match the first version-bearing line of either.
CLANG_MAJOR=$($CC --version | sed -n 's/.*version \([0-9][0-9]*\).*/\1/p' | head -1)
PROFDATA_MAJOR=$($PROFDATA --version | sed -n 's/.*version \([0-9][0-9]*\).*/\1/p' | head -1)
[ -n "$CLANG_MAJOR" ] || fatal 'cannot read the clang major version'
[ -n "$PROFDATA_MAJOR" ] || fatal 'cannot read the llvm-profdata major version'
[ "$CLANG_MAJOR" = "$PROFDATA_MAJOR" ] ||
	fatal "toolchain mismatch: clang major $CLANG_MAJOR, llvm-profdata major $PROFDATA_MAJOR"

RUN_ID=$(date -u +%Y%m%dT%H%M%SZ)-$$
RUN=$PGO_ROOT/runs/$RUN_ID
[ ! -e "$RUN" ] || fatal "run directory already exists: $RUN"
mkdir -p "$RUN/src" "$RUN/build" "$RUN/bin" "$RUN/gen" "$RUN/artifacts" \
	"$RUN/profiles/demo" "$RUN/profiles/admin" "$RUN/training" \
	"$RUN/guard" "$RUN/saved" "$RUN/data"
mkdir -p "$BIN" "$PGO_ROOT/runs"
rm -f "$PGO_ROOT/ready.tsv"

printf '[ajo] PGO run: %s\n' "$RUN"
printf '[ajo] syncing patched source\n'
cp -r "$REPO/vendor/quickjs/." "$RUN/src"
for patch_file in "$REPO"/patches/*.patch; do
	[ -e "$patch_file" ] || break
	patch -d "$RUN/src" -p1 -s < "$patch_file"
done

SOURCE_ROWS=$RUN/source-inputs.tsv
SOURCE_PATHS=$RUN/source-inputs.paths
SOURCE_PATHS_UNSORTED=$RUN/source-inputs.unsorted
(
	cd "$REPO"
	find vendor/quickjs patches src runtime vendor/tweetnacl -type f -print
) > "$SOURCE_PATHS_UNSORTED" || fatal 'cannot enumerate source inputs'
[ -s "$SOURCE_PATHS_UNSORTED" ] || fatal 'source input inventory is empty'
sort "$SOURCE_PATHS_UNSORTED" > "$SOURCE_PATHS" || fatal 'cannot sort source inputs'
: > "$SOURCE_ROWS"
while IFS= read -r source_path; do
	(cd "$REPO" && sha256sum "$source_path") >> "$SOURCE_ROWS" ||
		fatal "cannot hash source input: $source_path"
done < "$SOURCE_PATHS"
SOURCE_HASH=$(sha256sum "$SOURCE_ROWS" | awk '{ print $1 }')
[ -n "$SOURCE_HASH" ] || fatal 'source input hash is empty'

check_clang_cache() {
	cache=$1/CMakeCache.txt
	# -D without a type stores CMAKE_C_COMPILER as UNINITIALIZED, not FILEPATH,
	# and the value may be the bare command name. The Compiler-ID check below
	# is the authoritative one; this only rejects an obviously foreign value.
	compiler=$(sed -n 's/^CMAKE_C_COMPILER:[A-Z]*=//p' "$cache" | head -1)
	case "$compiler" in clang|clang-[0-9]*|*/clang|*/clang-[0-9]*) ;; *) fatal "CMake cache did not select clang in $1" ;; esac
	compiler_record=$(find "$1/CMakeFiles" -type f -name CMakeCCompiler.cmake | sed -n '1p')
	[ -n "$compiler_record" ] || fatal "CMake compiler record is missing in $1"
	if ! grep -Fx 'set(CMAKE_C_COMPILER_ID "Clang")' "$compiler_record" >/dev/null 2>&1; then
		fatal "CMake did not select Clang in $1"
	fi
}

configure_engine() {
	name=$1
	mode=$2
	build=$RUN/build/$name
	case "$mode" in
	plain)
		cmake -S "$RUN/src" -B "$build" -G Ninja \
			-DCMAKE_C_COMPILER="$CC" -DCMAKE_AR="$AR" -DCMAKE_RANLIB="$RANLIB" \
			-DCMAKE_BUILD_TYPE=MinSizeRel -DCMAKE_INTERPROCEDURAL_OPTIMIZATION=ON \
			-DQJS_BUILD_CLI_STATIC=ON -DQJS_DISABLE_PARSER=ON \
			-DQJS_BUILD_EXAMPLES=OFF > "$RUN/$name.log" 2>&1
		;;
	generate)
		cmake -S "$RUN/src" -B "$build" -G Ninja \
			-DCMAKE_C_COMPILER="$CC" -DCMAKE_AR="$AR" -DCMAKE_RANLIB="$RANLIB" \
			-DCMAKE_BUILD_TYPE=MinSizeRel -DCMAKE_INTERPROCEDURAL_OPTIMIZATION=ON \
			-DCMAKE_C_FLAGS=-fprofile-instr-generate \
			-DCMAKE_EXE_LINKER_FLAGS=-fprofile-instr-generate \
			-DQJS_BUILD_CLI_STATIC=ON -DQJS_DISABLE_PARSER=ON \
			-DQJS_BUILD_EXAMPLES=OFF > "$RUN/$name.log" 2>&1
		;;
	use)
		use_flags="-fprofile-instr-use=$RUN/merged.profdata -Wno-error=profile-instr-out-of-date"
		cmake -S "$RUN/src" -B "$build" -G Ninja \
			-DCMAKE_C_COMPILER="$CC" -DCMAKE_AR="$AR" -DCMAKE_RANLIB="$RANLIB" \
			-DCMAKE_BUILD_TYPE=MinSizeRel -DCMAKE_INTERPROCEDURAL_OPTIMIZATION=ON \
			-DCMAKE_C_FLAGS="$use_flags" -DCMAKE_EXE_LINKER_FLAGS="-fprofile-instr-use=$RUN/merged.profdata" \
			-DQJS_BUILD_CLI_STATIC=ON -DQJS_DISABLE_PARSER=ON \
			-DQJS_BUILD_EXAMPLES=OFF > "$RUN/$name.log" 2>&1
		;;
	*) fatal "unknown build mode: $mode" ;;
	esac
	check_clang_cache "$build"
	cmake --build "$build" --target qjs -j"$(nproc)" >> "$RUN/$name.log" 2>&1
}

build_runtime() {
	name=$1
	mode=$2
	build=$RUN/build/$name
	output=$RUN/bin/ajo-engine-$name
	map=$RUN/bin/ajo-engine-$name.map
	set -- -std=c11 -Os -DNDEBUG -Wall -Wextra -Werror -flto \
		-ffunction-sections -fdata-sections -fvisibility=hidden
	case "$mode" in
	plain) ;;
	generate) set -- "$@" -fprofile-instr-generate ;;
	use) set -- "$@" "-fprofile-instr-use=$RUN/merged.profdata" \
		-Wno-error=profile-instr-out-of-date \
		-Wno-error=profile-instr-unprofiled ;;
	*) fatal "unknown runtime build mode: $mode" ;;
	esac
	set -- "$@" -I "$RUN/src" \
		"$REPO/src/engine.c" "$REPO/src/loop.c" "$REPO/src/pool.c" \
		"$REPO/src/http.c" "$REPO/src/net.c" "$REPO/src/static.c" \
		"$REPO/src/app.c" "$REPO/src/fs.c" "$REPO/src/pages.c" "$REPO/src/ipc.c" \
		"$REPO/src/sqlite.c" "$REPO/src/crypto.c" "$REPO/src/age.c" "$REPO/src/sha256.c" \
		"$REPO/src/argon2.c" "$REPO/src/verify.c" "$REPO/src/ed25519.c" \
		"$RUN/gen/prelude.c" "$build/tweetnacl.o" "$build/libqjs.a" \
		-Wl,--gc-sections "-Wl,-Map,$map" -static-pie \
		-lsqlite3 -largon2 -lmbedtls -lmbedx509 -lmbedcrypto -lm -lpthread -o "$output"
	"$CC" "$@" > "$RUN/$name-host.log" 2>&1
	cp "$output" "$output-stripped"
	strip "$output-stripped"
}

build_profile() {
	name=$1
	mode=$2
	printf '[ajo] building %s parserless profile\n' "$name"
	configure_engine "$name" "$mode"
	set -- -std=c11 -Os -w -ffunction-sections -fdata-sections -fvisibility=hidden
	case "$mode" in
	plain) ;;
	generate) set -- "$@" -fprofile-instr-generate ;;
	use) set -- "$@" "-fprofile-instr-use=$RUN/merged.profdata" \
		-Wno-error=profile-instr-out-of-date ;;
	esac
	"$CC" "$@" -c "$REPO/vendor/tweetnacl/tweetnacl.c" \
		-o "$RUN/build/$name/tweetnacl.o" >> "$RUN/$name-host.log" 2>&1
	build_runtime "$name" "$mode"
}

printf '[ajo] building Clang build-host tools\n'
TOOLS_BUILD=$RUN/build/tools
cmake -S "$RUN/src" -B "$TOOLS_BUILD" -G Ninja \
	-DCMAKE_C_COMPILER="$CC" -DCMAKE_AR="$AR" -DCMAKE_RANLIB="$RANLIB" \
	-DCMAKE_BUILD_TYPE=Release -DQJS_BUILD_EXAMPLES=OFF > "$RUN/tools.log" 2>&1
check_clang_cache "$TOOLS_BUILD"
cmake --build "$TOOLS_BUILD" --target qjs qjs-libc -j"$(nproc)" >> "$RUN/tools.log" 2>&1
"$CC" -std=c11 -O3 -DNDEBUG -Wall -Wextra -Werror -fvisibility=hidden \
	-I "$RUN/src" "$REPO/src/precompiler.c" \
	"$TOOLS_BUILD/libqjs.a" "$TOOLS_BUILD/libqjs-libc.a" -lm -lpthread \
	-o "$RUN/bin/ajo-engine-precompiler"
"$RUN/bin/ajo-engine-precompiler" "$REPO/runtime/prelude.js" "$RUN/gen/prelude.c"
"$CC" -std=c11 -O3 -DNDEBUG -Wall -Wextra -Werror -fvisibility=hidden \
	-I "$RUN/src" "$REPO/src/compiler.c" "$REPO/src/sha256.c" \
	"$TOOLS_BUILD/libqjs.a" "$TOOLS_BUILD/libqjs-libc.a" -lm -lpthread \
	-o "$RUN/bin/ajo-engine-compiler"
"$CC" -std=c11 -O2 -DNDEBUG -Wall -Wextra -Werror -fvisibility=hidden \
	-I "$RUN/src" -I "$REPO/src" "$REPO/src/test262-compile.c" \
	"$REPO/src/sha256.c" "$TOOLS_BUILD/libqjs.a" "$TOOLS_BUILD/libqjs-libc.a" \
	-lm -lpthread -o "$RUN/bin/ajo-engine-test262-compile"

printf '[ajo] sealing stripped training artifacts\n'
"$RUN/bin/ajo-engine-compiler" --input "$DEMO_DESCRIPTOR" --output "$RUN/artifacts/demo"
"$RUN/bin/ajo-engine-compiler" --input "$ADMIN_DESCRIPTOR" --output "$RUN/artifacts/admin"
"$RUN/bin/ajo-engine-compiler" "$ADMIN_TESTS/auth-session.js" "$RUN/artifacts/admin-session"
"$RUN/bin/ajo-engine-compiler" --input "$BACKUP_DESCRIPTOR" --output "$RUN/artifacts/admin-backup"
"$RUN/bin/ajo-engine-compiler" --input "$BACKUP_INSPECT_DESCRIPTOR" --output "$RUN/artifacts/admin-backup-inspect"

TRAINING_MANIFEST=$RUN/training/manifest.tsv
{
	printf 'ajo-pgo-training/v1\tkey\tvalue\n'
	printf 'ajo-pgo-training/v1\tdemo\tfresh boot; readiness /login; first /login; 50 sequential /login SSRs\n'
	printf 'ajo-pgo-training/v1\tadmin\tfresh boot; readiness /login; first /login; 50 sequential /login SSRs\n'
	printf 'ajo-pgo-training/v1\tadmin-function\tauth helper; dashboard HTML+JSON; per-app HTML+JSON; action; mail; SSE\n'
	printf 'ajo-pgo-training/v1\tadmin-backup\tone complete cold backup harness pass\n'
	printf 'ajo-pgo-training/v1\tdemo-descriptor-sha256\t%s\n' "$(sha256sum "$DEMO_DESCRIPTOR" | awk '{ print $1 }')"
	printf 'ajo-pgo-training/v1\tadmin-descriptor-sha256\t%s\n' "$(sha256sum "$ADMIN_DESCRIPTOR" | awk '{ print $1 }')"
	printf 'ajo-pgo-training/v1\tauth-session-source-sha256\t%s\n' "$(sha256sum "$ADMIN_TESTS/auth-session.js" | awk '{ print $1 }')"
	printf 'ajo-pgo-training/v1\tadmin-function-harness-sha256\t%s\n' "$(sha256sum "$ADMIN_TESTS/function.sh" | awk '{ print $1 }')"
	printf 'ajo-pgo-training/v1\tadmin-backup-harness-sha256\t%s\n' "$(sha256sum "$ADMIN_TESTS/backup.sh" | awk '{ print $1 }')"
	printf 'ajo-pgo-training/v1\tbackup-descriptor-sha256\t%s\n' "$(sha256sum "$BACKUP_DESCRIPTOR" | awk '{ print $1 }')"
	printf 'ajo-pgo-training/v1\tbackup-inspect-descriptor-sha256\t%s\n' "$(sha256sum "$BACKUP_INSPECT_DESCRIPTOR" | awk '{ print $1 }')"
	printf 'ajo-pgo-training/v1\torchestrator-sha256\t%s\n' "$(sha256sum "$REPO/scripts/pgo.sh" | awk '{ print $1 }')"
	printf 'ajo-pgo-training/v1\tfootprint-harness-sha256\t%s\n' "$(sha256sum "$REPO/scripts/footprint.sh" | awk '{ print $1 }')"
	printf 'ajo-pgo-training/v1\tworld-harness-sha256\t%s\n' "$(sha256sum "$REPO/scripts/p6-world.sh" | awk '{ print $1 }')"
	find "$ADMIN_FIXTURES" -type f -exec sha256sum {} \; | sort -k2 > "$RUN/training/admin-fixtures.tsv"
	printf 'ajo-pgo-training/v1\tadmin-fixtures-sha256\t%s\n' "$(sha256sum "$RUN/training/admin-fixtures.tsv" | awk '{ print $1 }')"
	printf 'ajo-pgo-training/v1\tdemo-manifest-sha256\t%s\n' "$(sha256sum "$RUN/artifacts/demo/manifest.json" | awk '{ print $1 }')"
	printf 'ajo-pgo-training/v1\tadmin-manifest-sha256\t%s\n' "$(sha256sum "$RUN/artifacts/admin/manifest.json" | awk '{ print $1 }')"
	printf 'ajo-pgo-training/v1\tauth-session-manifest-sha256\t%s\n' "$(sha256sum "$RUN/artifacts/admin-session/manifest.json" | awk '{ print $1 }')"
	printf 'ajo-pgo-training/v1\tbackup-manifest-sha256\t%s\n' "$(sha256sum "$RUN/artifacts/admin-backup/manifest.json" | awk '{ print $1 }')"
	printf 'ajo-pgo-training/v1\tbackup-inspect-manifest-sha256\t%s\n' "$(sha256sum "$RUN/artifacts/admin-backup-inspect/manifest.json" | awk '{ print $1 }')"
} > "$TRAINING_MANIFEST"

build_profile plain plain
build_profile generate generate
INSTRUMENTED=$RUN/bin/ajo-engine-generate-stripped
[ -z "$(find "$RUN/profiles" -type f -name '*.profraw' -print -quit)" ] ||
	fatal 'raw profile files predate this training run'

create_world() {
	[ ! -e /ajo ] || fatal '/ajo appeared before the admin scenario'
	p6_admin_world_create "$ADMIN_FIXTURES"
	WORLD_CREATED=1
}

admin_environment() {
	export APP_SECRET=admin-pgo-training-test-only-secret-000000000000
	export DATABASE_PATH=admin.sqlite TRUST_PROXY=false
	export AJO_APPS_FILE=/ajo/state/apps/apps.tsv AJO_BACKUP_RECEIPT=/ajo/data/backup-receipt.tsv
	export AJO_CERTS_FILE=/ajo/state/certs/certs.tsv AJO_DATA_FILE=/ajo/state/data/data.tsv
	export AJO_IMAGES_FILE=/ajo/state/images/images.tsv AJO_LOGS_DIR=/ajo/logs
	export AJO_MAIL_FILE=/ajo/data/mail.json AJO_OPS_FIFO=/ajo/ops/requests
	export AJO_OPS_RESULT=/ajo/state/ops/last.tsv AJO_ORIGINS=http://127.0.0.1:18082
	export AJO_PORTS_FILE=/ajo/state/ports/ports.tsv AJO_PREVIEWS_FILE=/ajo/state/previews/previews.tsv
	export AJO_RP_ID=localhost AJO_SECURITY_FILE=/ajo/state/security/security.tsv
	export AJO_STATE_FILE=/ajo/state/host.tsv AJO_TICK_MS=60000
}

printf '[ajo] training demo serving loop\n'
LLVM_PROFILE_FILE="$RUN/profiles/demo/%m-%p.profraw" \
	APP_SECRET=ajo-e2e-only-secret-000000000001 \
	AJO_E2E_CONTROL=ajo-e2e-only-secret-000000000001 AJO_TIMING=1 DATABASE_PATH=e2e.sqlite \
	sh "$REPO/scripts/footprint.sh" --runtime "$INSTRUMENTED" \
		--artifact "$RUN/artifacts/demo" --descriptor "$DEMO_DESCRIPTOR" --name demo-training \
		--output "$RUN/training/demo" --port 18081 --host 0.0.0.0 --request-path /login --runs 1 \
		--idle-seconds 0 --data-parent "$RUN/data"

printf '[ajo] training admin serving loop\n'
create_world
admin_environment
LLVM_PROFILE_FILE="$RUN/profiles/admin/%m-%p.profraw" sh "$REPO/scripts/footprint.sh" \
	--runtime "$INSTRUMENTED" --artifact "$RUN/artifacts/admin" \
	--descriptor "$ADMIN_DESCRIPTOR" --name admin-training --output "$RUN/training/admin" \
	--port 18082 --request-path /login --runs 1 --idle-seconds 0 --data-parent /ajo/data
remove_world

stage_originals() {
	[ "$STAGED" -eq 0 ] || return 0
	for name in ajo-engine ajo-engine-compiler ajo-engine-test262-compile ajo-engine-test262-run; do
		if [ -f "$BIN/$name" ]; then mv "$BIN/$name" "$RUN/saved/$name"; fi
	done
	for name in admin-artifact admin-session-artifact admin-backup-artifact admin-backup-inspect-artifact; do
		if [ -d "$WORK/$name" ]; then mv "$WORK/$name" "$RUN/saved/$name"; fi
	done
	cp -r "$RUN/artifacts/admin" "$WORK/admin-artifact"
	cp -r "$RUN/artifacts/admin-session" "$WORK/admin-session-artifact"
	cp -r "$RUN/artifacts/admin-backup" "$WORK/admin-backup-artifact"
	cp -r "$RUN/artifacts/admin-backup-inspect" "$WORK/admin-backup-inspect-artifact"
	STAGED=1
}

install_guard_tools() {
	runtime=$1
	runner=$2
	cp "$runtime" "$BIN/.ajo-pgo.$$"
	mv "$BIN/.ajo-pgo.$$" "$BIN/ajo-engine"
	cp "$RUN/bin/ajo-engine-compiler" "$BIN/.compiler-pgo.$$"
	mv "$BIN/.compiler-pgo.$$" "$BIN/ajo-engine-compiler"
	cp "$RUN/bin/ajo-engine-test262-compile" "$BIN/.ajo-test262-compile-pgo.$$"
	mv "$BIN/.ajo-test262-compile-pgo.$$" "$BIN/ajo-engine-test262-compile"
	if [ -n "$runner" ]; then
		cp "$runner" "$BIN/.ajo-test262-run-pgo.$$"
		mv "$BIN/.ajo-test262-run-pgo.$$" "$BIN/ajo-engine-test262-run"
	fi
}

stage_originals
install_guard_tools "$INSTRUMENTED" ''
printf '[ajo] training authenticated admin function harness\n'
LLVM_PROFILE_FILE="$RUN/profiles/admin/%m-%p.profraw" sh "$ADMIN_TESTS/function.sh" \
	> "$RUN/training/admin-function.log" 2>&1 || {
		sed -n '1,240p' "$RUN/training/admin-function.log" >&2
		fatal 'instrumented admin function training failed'
	}
printf '[ajo] training one cold admin backup harness pass\n'
LLVM_PROFILE_FILE="$RUN/profiles/admin/%m-%p.profraw" sh "$ADMIN_TESTS/backup.sh" \
	> "$RUN/training/admin-backup.log" 2>&1 || {
		sed -n '1,240p' "$RUN/training/admin-backup.log" >&2
		fatal 'instrumented admin backup training failed'
	}

{
	printf 'ajo-pgo-training-result/v1\tscenario\tkey\tvalue\n'
	for scenario in demo admin; do
		scenario_report=$RUN/training/$scenario/report.tsv
		first_status=$(awk -F '\t' '$4 == "first-ssr" && $6 == "http-status" { print $7; exit }' "$scenario_report")
		first_hash=$(awk -F '\t' '$4 == "first-ssr" && $6 == "body-sha256" { print $7; exit }' "$scenario_report")
		request_count=$(awk -F '\t' '$4 == "fifty-ssr" && $6 == "requests" { print $7; exit }' "$scenario_report")
		trace_hash=$(sha256sum "$RUN/training/$scenario/run-1/fifty.responses.tsv" | awk '{ print $1 }')
		[ -n "$first_status" ] && [ -n "$first_hash" ] && [ -n "$request_count" ] && [ -n "$trace_hash" ] ||
			fatal "$scenario training result is incomplete"
		printf 'ajo-pgo-training-result/v1\t%s\tfirst-http-status\t%s\n' "$scenario" "$first_status"
		printf 'ajo-pgo-training-result/v1\t%s\tfirst-body-sha256\t%s\n' "$scenario" "$first_hash"
		printf 'ajo-pgo-training-result/v1\t%s\tcompleted-login-requests\t%s\n' "$scenario" "$request_count"
		printf 'ajo-pgo-training-result/v1\t%s\tlogin-trace-sha256\t%s\n' "$scenario" "$trace_hash"
	done
	printf 'ajo-pgo-training-result/v1\tadmin-function\tcompleted-assertions\t%s\n' \
		"$(awk '$1 == "PASS" { count++ } END { print count + 0 }' "$RUN/training/admin-function.log")"
	printf 'ajo-pgo-training-result/v1\tadmin-function\tlog-sha256\t%s\n' \
		"$(sha256sum "$RUN/training/admin-function.log" | awk '{ print $1 }')"
	printf 'ajo-pgo-training-result/v1\tadmin-backup\tcompleted-assertions\t%s\n' \
		"$(awk '$1 == "PASS" { count++ } END { print count + 0 }' "$RUN/training/admin-backup.log")"
	printf 'ajo-pgo-training-result/v1\tadmin-backup\tlog-sha256\t%s\n' \
		"$(sha256sum "$RUN/training/admin-backup.log" | awk '{ print $1 }')"
} > "$RUN/training/result.tsv"

for scenario in demo admin; do
	raw_count=$(find "$RUN/profiles/$scenario" -type f -name '*.profraw' -size +0c | awk 'END { print NR + 0 }')
	[ "$raw_count" -ge 1 ] || fatal "$scenario training produced no non-empty raw profile"
	printf '[ajo] %s raw profiles: %s\n' "$scenario" "$raw_count"
done
find "$RUN/profiles" -type f -name '*.profraw' -size +0c | sort > "$RUN/profile-files.txt"
[ -s "$RUN/profile-files.txt" ] || fatal 'training produced no mergeable raw profiles'
set -- merge -sparse -o "$RUN/merged.profdata"
while IFS= read -r raw_file; do set -- "$@" "$raw_file"; done < "$RUN/profile-files.txt"
"$PROFDATA" "$@"
[ -s "$RUN/merged.profdata" ] || fatal 'llvm-profdata produced an empty profile'

build_profile use use
PGO_CANDIDATE=$RUN/bin/ajo-engine-use-stripped
"$CC" -std=c11 -O2 -DNDEBUG -Wall -Wextra -Werror -fvisibility=hidden -flto \
	-I "$RUN/src" -I "$REPO/src" -c "$REPO/src/test262-run.c" \
	-o "$RUN/build/use/test262-run.o"
"$CC" -std=c11 -O2 -DNDEBUG -Wall -Wextra -Werror -fvisibility=hidden -flto \
	-I "$RUN/src" -I "$REPO/src" -c "$REPO/src/sha256.c" \
	-o "$RUN/build/use/test262-sha256.o"
"$CC" -flto "$RUN/build/use/test262-run.o" "$RUN/build/use/test262-sha256.o" \
	"$RUN/build/use/libqjs.a" -lm -lpthread \
	-o "$RUN/bin/ajo-engine-test262-run-pgo"

printf '[ajo] guarding optimized candidate with the full regression\n'
install_guard_tools "$PGO_CANDIDATE" "$RUN/bin/ajo-engine-test262-run-pgo"
sh "$REPO/scripts/regress.sh" > "$RUN/guard/regression.log" 2>&1 || {
	sed -n '1,240p' "$RUN/guard/regression.log" >&2
	fatal 'optimized candidate failed the regression'
}
printf '[ajo] guarding optimized parserless library with Gate 2A\n'
sh "$REPO/scripts/gate2a.sh" > "$RUN/guard/gate2a.log" 2>&1 || {
	sed -n '1,240p' "$RUN/guard/gate2a.log" >&2
	fatal 'optimized candidate failed Gate 2A'
}

printf '[ajo] guarding optimized demo serving loop\n'
sh "$REPO/scripts/footprint.sh" --runtime "$PGO_CANDIDATE" \
	--artifact "$RUN/artifacts/demo" --descriptor "$DEMO_DESCRIPTOR" --name demo-guard \
	--output "$RUN/guard/demo" --port 18081 --host 0.0.0.0 --request-path /login --runs 1 \
	--idle-seconds 0 --data-parent "$RUN/data"
printf '[ajo] guarding optimized admin serving loop\n'
create_world
admin_environment
sh "$REPO/scripts/footprint.sh" --runtime "$PGO_CANDIDATE" \
	--artifact "$RUN/artifacts/admin" --descriptor "$ADMIN_DESCRIPTOR" --name admin-guard \
	--output "$RUN/guard/admin" --port 18082 --request-path /login --runs 1 \
	--idle-seconds 0 --data-parent /ajo/data
remove_world

printf '[ajo] guarding optimized admin function harness assertions\n'
sh "$ADMIN_TESTS/function.sh" > "$RUN/guard/admin-function.log" 2>&1 || {
	sed -n '1,240p' "$RUN/guard/admin-function.log" >&2
	fatal 'optimized candidate failed the admin function harness'
}
printf '[ajo] guarding optimized admin backup harness assertions\n'
sh "$ADMIN_TESTS/backup.sh" > "$RUN/guard/admin-backup.log" 2>&1 || {
	sed -n '1,240p' "$RUN/guard/admin-backup.log" >&2
	fatal 'optimized candidate failed the admin backup harness'
}

TRAINING_HASH=$(sha256sum "$TRAINING_MANIFEST" | awk '{ print $1 }')
PROFILE_HASH=$(sha256sum "$RUN/merged.profdata" | awk '{ print $1 }')
PLAIN_HASH=$(sha256sum "$RUN/bin/ajo-engine-plain-stripped" | awk '{ print $1 }')
PGO_HASH=$(sha256sum "$PGO_CANDIDATE" | awk '{ print $1 }')
ENGINE_PIN=$(sed -n 's/^[[:space:]]*"engine": "\([^"]*\)",$/\1/p' "$RUN/artifacts/demo/manifest.json")
VENDOR_COMMIT=$(sed -n 's/^commit: //p' "$REPO/vendor/quickjs/VENDOR")
[ -n "$TRAINING_HASH" ] && [ -n "$PROFILE_HASH" ] && [ -n "$PLAIN_HASH" ] &&
	[ -n "$PGO_HASH" ] && [ -n "$ENGINE_PIN" ] && [ -n "$VENDOR_COMMIT" ] ||
	fatal 'ready-record identity is incomplete'

READY=$RUN/ready.tsv
{
	printf 'ajo-pgo-ready/v1\tkey\tvalue\n'
	printf 'ajo-pgo-ready/v1\trun\t%s\n' "$RUN_ID"
	printf 'ajo-pgo-ready/v1\tvendor-commit\t%s\n' "$VENDOR_COMMIT"
	printf 'ajo-pgo-ready/v1\tsource-tree-sha256\t%s\n' "$SOURCE_HASH"
	printf 'ajo-pgo-ready/v1\tcompiler\t%s\n' "$($CC --version | sed -n '1p')"
	printf 'ajo-pgo-ready/v1\tbuild-flags\t%s\n' '-Os -flto -ffunction-sections -fdata-sections -fvisibility=hidden -Wl,--gc-sections -static-pie; MinSizeRel IPO; QJS_DISABLE_PARSER; profile generate/use'
	printf 'ajo-pgo-ready/v1\tengine-pin\t%s\n' "$ENGINE_PIN"
	printf 'ajo-pgo-ready/v1\ttraining-manifest-sha256\t%s\n' "$TRAINING_HASH"
	printf 'ajo-pgo-ready/v1\tprofdata-sha256\t%s\n' "$PROFILE_HASH"
	printf 'ajo-pgo-ready/v1\tplain-executable-sha256\t%s\n' "$PLAIN_HASH"
	printf 'ajo-pgo-ready/v1\tpgo-executable-sha256\t%s\n' "$PGO_HASH"
	printf 'ajo-pgo-ready/v1\tguards\tregression; gate2a; demo loop; admin loop; admin function; admin backup\n'
} > "$READY"

cp "$RUN/bin/ajo-engine-plain-stripped" "$BIN/.ajo-engine-release-stripped.$$"
mv "$BIN/.ajo-engine-release-stripped.$$" "$BIN/ajo-engine-release-stripped"
cp "$RUN/bin/ajo-engine-plain.map" "$BIN/.ajo-engine-release.map.$$"
mv "$BIN/.ajo-engine-release.map.$$" "$BIN/ajo-engine-release.map"
cp "$PGO_CANDIDATE" "$BIN/.ajo-engine-pgo-stripped.$$"
mv "$BIN/.ajo-engine-pgo-stripped.$$" "$BIN/ajo-engine-pgo-stripped"
cp "$RUN/bin/ajo-engine-use.map" "$BIN/.ajo-engine-pgo.map.$$"
mv "$BIN/.ajo-engine-pgo.map.$$" "$BIN/ajo-engine-pgo.map"
cp "$READY" "$PGO_ROOT/.ready.tsv.$$"
mv "$PGO_ROOT/.ready.tsv.$$" "$PGO_ROOT/ready.tsv"

restore_staged
COMPLETE=1
printf '[ajo] plain Clang stripped: %s bytes\n' "$(stat -c %s "$BIN/ajo-engine-release-stripped")"
printf '[ajo] PGO stripped: %s bytes\n' "$(stat -c %s "$BIN/ajo-engine-pgo-stripped")"
printf '[ajo] PGO ready: %s\n' "$PGO_ROOT/ready.tsv"
