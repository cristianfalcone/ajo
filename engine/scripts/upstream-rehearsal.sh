#!/bin/sh
# Rehearse a synthetic QuickJS-NG tag update without mutating the real tree.
# Usage: scripts/upstream-rehearsal.sh --output /root/ajo/upstream-rehearsal-YYYYMMDD
set -eu
# No noglob: the ordered patch stack and fixed regression list use deliberate globs/splitting.
LC_ALL=C
export LC_ALL

REPO=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
DEMO_DESCRIPTOR=${AJO_DEMO_DESCRIPTOR:-$REPO/../ajo-kit/packages/demo/.ajo/compiler.json}
ADMIN_DESCRIPTOR=${AJO_ADMIN_DESCRIPTOR:-$REPO/../ajo-server/packages/admin/.ajo/compiler.json}
OUTPUT=
PORT=18087
TEMP=
OUTPUT_TEMP=
COMPLETE=0
DEMO_PID=

fatal() {
	printf '[ajo] [error] upstream rehearsal: %s\n' "$1" >&2
	exit 1
}

usage() {
	printf 'usage: upstream-rehearsal.sh --output <new-directory> [--port <1024-65535>]\n' >&2
	exit 1
}

while [ "$#" -gt 0 ]; do
	case "$1" in
	--output) [ "$#" -ge 2 ] || usage; OUTPUT=$2; shift 2 ;;
	--port) [ "$#" -ge 2 ] || usage; PORT=$2; shift 2 ;;
	*) usage ;;
	esac
done

[ -n "$OUTPUT" ] || usage
case "$OUTPUT" in
/root/ajo/*|/tmp/*) ;;
*) fatal 'output must be an absolute path below /root/ajo or /tmp' ;;
esac
case "$OUTPUT/" in
*'/../'*|*'/./'*|*'//'*) fatal 'output contains a non-canonical path segment' ;;
esac
case "$OUTPUT" in *"	"*|*"
"*) fatal 'output contains control characters' ;; esac
case "$PORT" in ''|*[!0-9]*) fatal 'port must be numeric' ;; esac
[ "$PORT" -ge 1024 ] && [ "$PORT" -le 65535 ] || fatal 'port is outside 1024-65535'
[ ! -e "$OUTPUT" ] && [ ! -L "$OUTPUT" ] || fatal 'output already exists'

[ "$(cat /etc/alpine-release 2>/dev/null)" = 3.24.1 ] ||
	fatal 'the rehearsal requires the Alpine 3.24.1 builder'
for rehearsal_tool in awk basename cat cc cmake cmp cp curl diff dirname find git grep \
	mkdir mktemp mv ninja nproc patch readlink rm sed sh sha256sum sleep sort stat strip tail; do
	command -v "$rehearsal_tool" >/dev/null 2>&1 || fatal "$rehearsal_tool is required"
done

[ -f "$REPO/src/artifact.h" ] || fatal 'src/artifact.h is missing'
[ -f "$REPO/runtime/prelude.js" ] || fatal 'runtime prelude is missing'
[ -f "$DEMO_DESCRIPTOR" ] || fatal 'demo staging descriptor is missing'
[ -f "$ADMIN_DESCRIPTOR" ] || fatal 'admin staging descriptor is missing'
[ -f "$REPO/patches/0001-build-host-bytecode-visitor.patch" ] ||
	fatal 'the P6 build-host visitor patch is missing'

JOBS=$(nproc) || fatal 'cannot determine build parallelism'
case "$JOBS" in ''|*[!0-9]*) fatal 'nproc returned a non-numeric value' ;; esac
[ "$JOBS" -ge 1 ] || fatal 'nproc returned zero'

OUTPUT_PARENT=$(dirname "$OUTPUT")
mkdir -p "$OUTPUT_PARENT" || fatal 'cannot create output parent'
OUTPUT_PARENT=$(readlink -f "$OUTPUT_PARENT") || fatal 'cannot resolve output parent'
OUTPUT="$OUTPUT_PARENT/$(basename "$OUTPUT")"
case "$OUTPUT" in /root/ajo/*|/tmp/*) ;; *) fatal 'resolved output left the allowed roots' ;; esac
[ ! -e "$OUTPUT" ] && [ ! -L "$OUTPUT" ] || fatal 'resolved output already exists'
OUTPUT_TEMP="$OUTPUT.tmp.$$"
[ ! -e "$OUTPUT_TEMP" ] && [ ! -L "$OUTPUT_TEMP" ] || fatal 'temporary output already exists'
TEMP=$(mktemp -d /tmp/ajo-upstream-rehearsal.XXXXXX) || fatal 'cannot create scratch directory'
mkdir -p "$OUTPUT_TEMP/logs" "$OUTPUT_TEMP/evidence"

stop_demo() {
	[ -n "$DEMO_PID" ] || return 0
	if kill -0 "$DEMO_PID" 2>/dev/null; then
		if ! kill "$DEMO_PID" 2>/dev/null; then :; fi
		stop_count=0
		while kill -0 "$DEMO_PID" 2>/dev/null && [ "$stop_count" -lt 100 ]; do
			stop_count=$((stop_count + 1))
			sleep 0.05
		done
		if kill -0 "$DEMO_PID" 2>/dev/null; then
			if ! kill -9 "$DEMO_PID" 2>/dev/null; then :; fi
		fi
	fi
	if ! wait "$DEMO_PID" 2>/dev/null; then :; fi
	DEMO_PID=
}

cleanup() {
	cleanup_status=$?
	trap - 0 1 2 15
	set +e
	stop_demo
	case "$TEMP" in
	/tmp/ajo-upstream-rehearsal.*) [ ! -d "$TEMP" ] || rm -rf "$TEMP" ;;
	esac
	if [ "$COMPLETE" -ne 1 ] && [ -n "$OUTPUT_TEMP" ] && [ -d "$OUTPUT_TEMP" ]; then
		rm -rf "$OUTPUT_TEMP"
	fi
	exit "$cleanup_status"
}
trap cleanup 0
trap 'exit 129' 1
trap 'exit 130' 2
trap 'exit 143' 15

REPORT="$OUTPUT_TEMP/receipt.tsv"
printf 'ajo-upstream-rehearsal/v1\tstep\tkey\tvalue\tunit\n' > "$REPORT"

receipt() {
	[ -n "$1" ] && [ -n "$2" ] && [ -n "$3" ] && [ -n "$4" ] ||
		fatal 'receipt row contains an empty field'
	case "$1$2$3$4" in
	*"	"*|*"
"*) fatal 'receipt field contains a control character' ;;
	esac
	if [ "$4" = sha256 ]; then
		case "$3" in
		????????????????????????????????????????????????????????????????)
			case "$3" in *[!0-9a-f]*) fatal "receipt hash $2 is not hexadecimal" ;; esac
			;;
		*) fatal "receipt hash $2 has the wrong length" ;;
		esac
	fi
	printf 'ajo-upstream-rehearsal/v1\t%s\t%s\t%s\t%s\n' \
		"$1" "$2" "$3" "$4" >> "$REPORT"
}

file_hash() {
	file_hash_line=$(sha256sum "$1") || return 1
	file_hash_value=${file_hash_line%% *}
	case "$file_hash_value" in
	????????????????????????????????????????????????????????????????) ;;
	*) return 1 ;;
	esac
	printf '%s\n' "$file_hash_value"
}

tree_hash() {
	tree_root=$1
	tree_prefix=$2
	(
		cd "$tree_root" || exit 1
		find . -type f -print
	) > "$tree_prefix.unsorted" || return 1
	sort "$tree_prefix.unsorted" > "$tree_prefix.paths" || return 1
	: > "$tree_prefix.hashes"
	while IFS= read -r tree_file; do
		tree_file_hash=$(file_hash "$tree_root/${tree_file#./}") || return 1
		printf '%s  %s\n' "$tree_file_hash" "$tree_file" >> "$tree_prefix.hashes" || return 1
	done < "$tree_prefix.paths"
	file_hash "$tree_prefix.hashes"
}

directory_bytes() {
	bytes_root=$1
	bytes_file=$2
	find "$bytes_root" -type f -exec stat -c %s {} \; > "$bytes_file" || return 1
	bytes_total=$(awk '{ total += $1 } END { print total + 0 }' "$bytes_file") || return 1
	case "$bytes_total" in ''|*[!0-9]*) return 1 ;; esac
	printf '%s\n' "$bytes_total"
}

manifest_pin() {
	sed -n 's/^[[:space:]]*"engine": "\([^"]*\)",$/\1/p' "$1"
}

manifest_schema() {
	sed -n '
		/^[[:space:]]*"schema": [0-9][0-9]*,$/ {
			s/^[[:space:]]*"schema": \([0-9][0-9]*\),$/\1/
			p
			q
		}
	' "$1"
}

if ! git -C "$REPO" diff --quiet -- vendor/quickjs vendor/tweetnacl patches src runtime \
	2> "$TEMP/input-diff.log"; then
	fatal 'tracked rehearsal inputs have unstaged changes'
fi
if ! git -C "$REPO" diff --cached --quiet -- vendor/quickjs vendor/tweetnacl patches src runtime \
	2> "$TEMP/input-cached-diff.log"; then
	fatal 'tracked rehearsal inputs have staged changes'
fi
git -C "$REPO" status --porcelain=v1 --untracked-files=no > "$TEMP/input-status" ||
	fatal 'cannot freeze git status'
[ ! -s "$TEMP/input-status" ] || fatal 'tracked worktree is not clean'
git -C "$REPO" status --porcelain=v1 --untracked-files=all -- \
	vendor/quickjs vendor/tweetnacl patches src runtime > "$TEMP/input-scope-status" ||
	fatal 'cannot freeze scoped git status'
[ ! -s "$TEMP/input-scope-status" ] || fatal 'rehearsal inputs contain untracked files'

HEAD=$(git -C "$REPO" rev-parse HEAD) || fatal 'cannot resolve repository HEAD'
BRANCH=$(git -C "$REPO" symbolic-ref --short HEAD) || fatal 'cannot resolve repository branch'
[ "$BRANCH" = main ] || fatal "rehearsal must run from main, found $BRANCH"
VENDOR_HASH_BEFORE=$(tree_hash "$REPO/vendor/quickjs" "$TEMP/vendor-before") ||
	fatal 'cannot hash the vendor tree'
PATCH_HASH_BEFORE=$(tree_hash "$REPO/patches" "$TEMP/patches-before") ||
	fatal 'cannot hash the patch stack'
INPUT_STATUS_HASH=$(file_hash "$TEMP/input-status") || fatal 'cannot hash input status'
INPUT_SCOPE_STATUS_HASH=$(file_hash "$TEMP/input-scope-status") ||
	fatal 'cannot hash scoped input status'
OLD_PIN=$(sed -n 's/^#define AJO_ENGINE_PIN "\([^"]*\)"$/\1/p' "$REPO/src/artifact.h")
[ -n "$OLD_PIN" ] || fatal 'cannot read AJO_ENGINE_PIN'
TEST262_PIN=$(awk -F '\t' '
	NR == 1 {
		if (NF != 8 || $1 != "ajo-test262-should-pass/v1" || $2 != "path" ||
			$3 != "mode" || $4 != "phase" || $5 != "type" || $6 != "features" ||
			$7 != "includes" || $8 != "source_pin") exit 1
		next
	}
	NF != 8 { exit 1 }
	NR == 2 { pin = $8 }
	$1 != "ajo-test262-should-pass/v1" || $8 != pin { exit 1 }
	END { if (NR < 2 || pin == "") exit 1; print pin }
' "$REPO/scripts/test262.should-pass.tsv") ||
	fatal 'cannot read the test262 pin'
case "$TEST262_PIN" in
????????????????????????????????????????) ;;
*) fatal 'test262 manifest has an invalid source pin' ;;
esac

receipt input head "$HEAD" git-commit
receipt input branch "$BRANCH" text
receipt input tracked-status-sha256 "$INPUT_STATUS_HASH" sha256
receipt input scoped-status-sha256 "$INPUT_SCOPE_STATUS_HASH" sha256
receipt input vendor-tree-sha256 "$VENDOR_HASH_BEFORE" sha256
receipt input patch-stack-sha256 "$PATCH_HASH_BEFORE" sha256
receipt input engine-pin "$OLD_PIN" text
receipt input test262-pin "$TEST262_PIN" git-commit
DEMO_SOURCE_DESCRIPTOR=$DEMO_DESCRIPTOR
DEMO_STAGING=$TEMP/demo-staging
DEMO_DATA=$TEMP/demo-data
cp -R "$(dirname "$DEMO_SOURCE_DESCRIPTOR")" "$DEMO_STAGING" ||
	fatal 'cannot stage the demo descriptor graph'
DEMO_DESCRIPTOR=$DEMO_STAGING/$(basename "$DEMO_SOURCE_DESCRIPTOR")
mkdir "$DEMO_DATA"
[ "$(grep -Fc '"roots": []' "$DEMO_DESCRIPTOR")" -eq 1 ] ||
	fatal 'demo descriptor does not have one replaceable empty fs root list'
sed "s|\"roots\": \[\]|\"roots\": [\"$DEMO_DATA\"]|" \
	"$DEMO_DESCRIPTOR" > "$TEMP/demo-descriptor.json" ||
	fatal 'cannot grant the rehearsal demo data root'
mv "$TEMP/demo-descriptor.json" "$DEMO_DESCRIPTOR" ||
	fatal 'cannot publish the rehearsal demo descriptor'
receipt input demo-source-descriptor-sha256 \
	"$(file_hash "$DEMO_SOURCE_DESCRIPTOR")" sha256
receipt input demo-descriptor-sha256 "$(file_hash "$DEMO_DESCRIPTOR")" sha256
receipt input admin-descriptor-sha256 "$(file_hash "$ADMIN_DESCRIPTOR")" sha256
cc --version > "$TEMP/cc-version" 2>&1 || fatal 'cannot identify cc'
cmake --version > "$TEMP/cmake-version" 2>&1 || fatal 'cannot identify cmake'
ninja --version > "$TEMP/ninja-version" 2>&1 || fatal 'cannot identify ninja'
receipt input cc "$(sed -n '1p' "$TEMP/cc-version")" text
receipt input cmake "$(sed -n '1p' "$TEMP/cmake-version")" text
receipt input ninja "$(sed -n '1p' "$TEMP/ninja-version")" text

PATCH_COUNT=0
FIRST_PATCH=
for patch_path in "$REPO"/patches/*.patch; do
	[ -e "$patch_path" ] || break
	PATCH_COUNT=$((PATCH_COUNT + 1))
	[ -n "$FIRST_PATCH" ] || FIRST_PATCH=$patch_path
	receipt input "patch.$PATCH_COUNT.$(basename "$patch_path")" \
		"$(file_hash "$patch_path")" sha256
done
[ "$PATCH_COUNT" -ge 1 ] || fatal 'the ordered patch stack is empty'
receipt input patch-count "$PATCH_COUNT" count
receipt input regression-harness-sha256 "$(file_hash "$REPO/scripts/regress.sh")" sha256

stage_repo() {
	stage_target=$1
	mkdir -p "$stage_target/vendor"
	cp -r "$REPO/vendor/quickjs" "$stage_target/vendor/quickjs"
	cp -r "$REPO/vendor/tweetnacl" "$stage_target/vendor/tweetnacl"
	cp -r "$REPO/src" "$stage_target/src"
	cp -r "$REPO/runtime" "$stage_target/runtime"
}

apply_stack() {
	apply_source=$1
	apply_log=$2
	: > "$apply_log"
	apply_count=0
	for apply_patch_path in "$REPO"/patches/*.patch; do
		[ -e "$apply_patch_path" ] || break
		apply_count=$((apply_count + 1))
		printf '[ajo] applying %s with --fuzz=0\n' "$(basename "$apply_patch_path")" >> "$apply_log"
		if patch --batch --forward --fuzz=0 -d "$apply_source" -p1 \
			< "$apply_patch_path" >> "$apply_log" 2>&1; then :
		else
			sed -n '1,240p' "$apply_log" >&2
			fatal "patch stack failed at $(basename "$apply_patch_path")"
		fi
	done
	[ "$apply_count" -eq "$PATCH_COUNT" ] || fatal 'patch stack count changed during rehearsal'
	find "$apply_source" -type f -name '*.rej' -print > "$TEMP/rejects" ||
		fatal 'cannot inspect patch rejects'
	[ ! -s "$TEMP/rejects" ] || fatal 'clean patch application left reject files'
}

BASE_REPO="$TEMP/old/repo"
CANDIDATE_REPO="$TEMP/new/repo"
CONFLICT_SOURCE="$TEMP/conflict-quickjs"
stage_repo "$BASE_REPO"
stage_repo "$CANDIDATE_REPO"

grep -Fqx '#define QJS_VERSION_PATCH 1' "$CANDIDATE_REPO/vendor/quickjs/quickjs.h" ||
	fatal 'synthetic version anchor changed'
sed -i 's/^#define QJS_VERSION_PATCH 1$/#define QJS_VERSION_PATCH 2/' \
	"$CANDIDATE_REPO/vendor/quickjs/quickjs.h"
grep -Fqx 'const char* JS_GetVersion(void) {' "$CANDIDATE_REPO/vendor/quickjs/quickjs.c" ||
	fatal 'synthetic quickjs.c anchor changed'
sed -i '/^const char\* JS_GetVersion(void) {$/i\/* Synthetic P6.7 upstream rehearsal marker; no semantic change. */' \
	"$CANDIDATE_REPO/vendor/quickjs/quickjs.c"
for vendor_anchor in \
	'tag: v0.16.1' \
	'commit: 954dc53628e36891f93c359aa60895c2ae3dac6b' \
	'pulled: 2026-08-08'; do
	[ "$(grep -Fc "$vendor_anchor" "$CANDIDATE_REPO/vendor/quickjs/VENDOR")" -eq 1 ] ||
		fatal "synthetic VENDOR anchor changed: $vendor_anchor"
done
sed -i \
	-e 's/tag: v0\.16\.1/tag: v0.16.2-rehearsal/' \
	-e 's/commit: 954dc53628e36891f93c359aa60895c2ae3dac6b/commit: synthetic-p6.7/' \
	-e 's/pulled: 2026-08-08/pulled: synthetic-rehearsal/' \
	"$CANDIDATE_REPO/vendor/quickjs/VENDOR"
for vendor_result in \
	'tag: v0.16.2-rehearsal' \
	'commit: synthetic-p6.7' \
	'pulled: synthetic-rehearsal'; do
	[ "$(grep -Fc "$vendor_result" "$CANDIDATE_REPO/vendor/quickjs/VENDOR")" -eq 1 ] ||
		fatal "synthetic VENDOR update failed: $vendor_result"
done

: > "$OUTPUT_TEMP/evidence/synthetic-upstream.diff"
for synthetic_file in quickjs.h quickjs.c VENDOR; do
	if diff -u -L "vendor/quickjs/$synthetic_file (baseline)" \
		-L "vendor/quickjs/$synthetic_file (synthetic)" \
		"$REPO/vendor/quickjs/$synthetic_file" \
		"$CANDIDATE_REPO/vendor/quickjs/$synthetic_file" \
		>> "$OUTPUT_TEMP/evidence/synthetic-upstream.diff"; then
		fatal "synthetic edit did not change $synthetic_file"
	else
		diff_status=$?
		[ "$diff_status" -eq 1 ] || fatal "cannot diff synthetic $synthetic_file"
	fi
done
receipt synthetic approach 'v0.16.1-to-v0.16.2-rehearsal; quickjs.c line-offset marker' text
receipt synthetic diff-sha256 "$(file_hash "$OUTPUT_TEMP/evidence/synthetic-upstream.diff")" sha256

cp -r "$CANDIDATE_REPO/vendor/quickjs" "$CONFLICT_SOURCE"
grep -Fqx 'JS_EXTERN int JS_ResolveModule(JSContext *ctx, JSValueConst obj);' \
	"$CONFLICT_SOURCE/quickjs.h" || fatal 'forced-conflict anchor changed'
sed -i 's/JS_ResolveModule(JSContext/JS_ResolveModule (JSContext/' \
	"$CONFLICT_SOURCE/quickjs.h"
if patch --batch --forward --dry-run --fuzz=0 -d "$CONFLICT_SOURCE" -p1 \
	< "$FIRST_PATCH" \
	> "$OUTPUT_TEMP/logs/forced-conflict.log" 2>&1; then
	fatal 'forced-conflict patch unexpectedly applied'
else
	CONFLICT_STATUS=$?
fi
grep -E 'FAILED|failed' "$OUTPUT_TEMP/logs/forced-conflict.log" >/dev/null 2>&1 ||
	fatal 'forced-conflict failure was not loud'
receipt patch forced-conflict expected-failure status
receipt patch forced-conflict-exit "$CONFLICT_STATUS" code
receipt patch forced-conflict-log-sha256 \
	"$(file_hash "$OUTPUT_TEMP/logs/forced-conflict.log")" sha256
receipt patch conflict-procedure \
	'stop; inspect failed hunk; rebase patch against candidate; rerun zero-fuzz apply and all gates' text

apply_stack "$BASE_REPO/vendor/quickjs" "$OUTPUT_TEMP/logs/baseline-patch.log"
apply_stack "$CANDIDATE_REPO/vendor/quickjs" "$OUTPUT_TEMP/logs/candidate-patch.log"
receipt patch clean-apply pass status
receipt patch clean-log-sha256 "$(file_hash "$OUTPUT_TEMP/logs/candidate-patch.log")" sha256
receipt patch baseline-tree-sha256 \
	"$(tree_hash "$BASE_REPO/vendor/quickjs" "$TEMP/baseline-patched-tree")" sha256
receipt patch candidate-tree-sha256 \
	"$(tree_hash "$CANDIDATE_REPO/vendor/quickjs" "$TEMP/candidate-patched-tree")" sha256

BC_VERSION=$(sed -n 's/^#define BC_VERSION \([0-9][0-9]*\)$/\1/p' \
	"$CANDIDATE_REPO/vendor/quickjs/quickjs.c")
[ -n "$BC_VERSION" ] || fatal 'cannot read candidate bytecode version'
NEW_PIN="quickjs-ng-0.16.2-bc$BC_VERSION"
grep -Fqx "#define AJO_ENGINE_PIN \"$OLD_PIN\"" "$CANDIDATE_REPO/src/artifact.h" ||
	fatal 'scratch engine-pin anchor changed'
sed -i "s|^#define AJO_ENGINE_PIN \"$OLD_PIN\"$|#define AJO_ENGINE_PIN \"$NEW_PIN\"|" \
	"$CANDIDATE_REPO/src/artifact.h"
grep -Fqx "#define AJO_ENGINE_PIN \"$NEW_PIN\"" "$CANDIDATE_REPO/src/artifact.h" ||
	fatal 'scratch engine-pin bump failed'
receipt pin old "$OLD_PIN" text
receipt pin new "$NEW_PIN" text
receipt pin bytecode-version "$BC_VERSION" integer

show_build_failure() {
	build_failure_log=$1
	build_failure_label=$2
	printf '[ajo] [error] %s failed; log tail:\n' "$build_failure_label" >&2
	tail -80 "$build_failure_log" >&2
	fatal "$build_failure_label failed"
}

build_world() {
	build_label=$1
	build_repo=$2
	build_root=$3
	build_source=$build_repo/vendor/quickjs
	mkdir -p "$build_root/bin" "$build_root/gen"

	printf '[ajo] %s: release engine\n' "$build_label"
	if cmake -S "$build_source" -B "$build_root/build-release" -G Ninja \
		-DCMAKE_BUILD_TYPE=Release -DQJS_BUILD_EXAMPLES=OFF \
		> "$build_root/build-release.log" 2>&1 &&
		cmake --build "$build_root/build-release" -j"$JOBS" \
		>> "$build_root/build-release.log" 2>&1; then :
	else show_build_failure "$build_root/build-release.log" "$build_label release build"
	fi

	printf '[ajo] %s: static upstream qjs\n' "$build_label"
	if cmake -S "$build_source" -B "$build_root/build-static" -G Ninja \
		-DCMAKE_BUILD_TYPE=MinSizeRel -DQJS_BUILD_CLI_STATIC=ON \
		-DCMAKE_INTERPROCEDURAL_OPTIMIZATION=ON -DQJS_BUILD_EXAMPLES=OFF \
		> "$build_root/build-static.log" 2>&1 &&
		cmake --build "$build_root/build-static" -j"$JOBS" \
		>> "$build_root/build-static.log" 2>&1; then :
	else show_build_failure "$build_root/build-static.log" "$build_label static build"
	fi
	cp "$build_root/build-static/qjs" "$build_root/bin/qjs-static-stripped"
	strip "$build_root/bin/qjs-static-stripped"

	printf '[ajo] %s: compiler profile\n' "$build_label"
	if cc -std=c11 -O3 -DNDEBUG -Wall -Wextra -Werror -fvisibility=hidden \
		-I "$build_source" "$build_repo/src/compiler.c" "$build_repo/src/sha256.c" \
		"$build_root/build-release/libqjs.a" "$build_root/build-release/libqjs-libc.a" \
		-lm -lpthread -o "$build_root/bin/ajo-engine-compiler" > "$build_root/compiler-build.log" 2>&1; then :
	else show_build_failure "$build_root/compiler-build.log" "$build_label compiler build"
	fi

	printf '[ajo] %s: runtime prelude re-embed\n' "$build_label"
	if cc -std=c11 -O3 -DNDEBUG -Wall -Wextra -Werror -fvisibility=hidden \
		-I "$build_source" "$build_repo/src/precompiler.c" \
		"$build_root/build-release/libqjs.a" "$build_root/build-release/libqjs-libc.a" \
		-lm -lpthread -o "$build_root/bin/ajo-engine-precompiler" \
		> "$build_root/precompile-build.log" 2>&1; then :
	else show_build_failure "$build_root/precompile-build.log" "$build_label precompile build"
	fi
	if "$build_root/bin/ajo-engine-precompiler" "$build_repo/runtime/prelude.js" \
		"$build_root/gen/prelude.c" > "$build_root/prelude.log" 2>&1; then :
	else show_build_failure "$build_root/prelude.log" "$build_label prelude generation"
	fi

	printf '[ajo] %s: parserless ajo profile\n' "$build_label"
	if cmake -S "$build_source" -B "$build_root/build-noparser" -G Ninja \
		-DCMAKE_BUILD_TYPE=MinSizeRel -DQJS_BUILD_CLI_STATIC=ON \
		-DCMAKE_INTERPROCEDURAL_OPTIMIZATION=ON -DQJS_DISABLE_PARSER=ON \
		-DQJS_BUILD_EXAMPLES=OFF > "$build_root/build-noparser.log" 2>&1 &&
		cmake --build "$build_root/build-noparser" --target qjs -j"$JOBS" \
		>> "$build_root/build-noparser.log" 2>&1; then :
	else show_build_failure "$build_root/build-noparser.log" "$build_label parserless build"
	fi
	if cc -std=c11 -Os -w -ffunction-sections -fdata-sections -fvisibility=hidden \
		-c "$build_repo/vendor/tweetnacl/tweetnacl.c" \
		-o "$build_root/build-noparser/tweetnacl.o" > "$build_root/tweetnacl-build.log" 2>&1; then :
	else show_build_failure "$build_root/tweetnacl-build.log" "$build_label tweetnacl build"
	fi
	if cc -std=c11 -Os -DNDEBUG -Wall -Wextra -Werror -flto -ffunction-sections \
		-fdata-sections -fvisibility=hidden -I "$build_source" \
		"$build_repo/src/engine.c" "$build_repo/src/loop.c" "$build_repo/src/pool.c" \
		"$build_repo/src/http.c" "$build_repo/src/net.c" "$build_repo/src/static.c" \
		"$build_repo/src/app.c" "$build_repo/src/fs.c" "$build_repo/src/pages.c" "$build_repo/src/ipc.c" \
		"$build_repo/src/sqlite.c" "$build_repo/src/crypto.c" "$build_repo/src/age.c" \
		"$build_repo/src/sha256.c" "$build_repo/src/argon2.c" \
		"$build_repo/src/verify.c" "$build_repo/src/ed25519.c" \
		"$build_root/gen/prelude.c" "$build_root/build-noparser/tweetnacl.o" \
		"$build_root/build-noparser/libqjs.a" -Wl,--gc-sections \
		-Wl,-Map,"$build_root/bin/ajo-engine.map" -static-pie -lsqlite3 -largon2 \
		-lmbedtls -lmbedx509 -lmbedcrypto -lm -lpthread -o "$build_root/bin/ajo-engine" \
		> "$build_root/ajo-build.log" 2>&1; then :
	else show_build_failure "$build_root/ajo-build.log" "$build_label ajo build"
	fi
	cp "$build_root/bin/ajo-engine" "$build_root/bin/ajo-engine-stripped"
	strip "$build_root/bin/ajo-engine-stripped"
}

BASE_BUILD="$TEMP/old/build"
CANDIDATE_BUILD="$TEMP/new/build"
build_world baseline "$BASE_REPO" "$BASE_BUILD"
build_world candidate "$CANDIDATE_REPO" "$CANDIDATE_BUILD"
ln -s "$CANDIDATE_REPO/vendor/quickjs" "$CANDIDATE_BUILD/src" ||
	fatal 'cannot expose the candidate source layout to regression compilers'

report_binary() {
	binary_name=$1
	old_binary=$2
	new_binary=$3
	old_size=$(stat -c %s "$old_binary") || fatal "cannot size old $binary_name"
	new_size=$(stat -c %s "$new_binary") || fatal "cannot size new $binary_name"
	case "$old_size" in ''|*[!0-9]*) fatal "invalid old $binary_name size" ;; esac
	case "$new_size" in ''|*[!0-9]*) fatal "invalid new $binary_name size" ;; esac
	receipt size "$binary_name.old" "$old_size" bytes
	receipt size "$binary_name.new" "$new_size" bytes
	receipt size "$binary_name.delta" "$((new_size - old_size))" bytes
	receipt hash "$binary_name.old" "$(file_hash "$old_binary")" sha256
	receipt hash "$binary_name.new" "$(file_hash "$new_binary")" sha256
}

report_binary qjs-static-stripped "$BASE_BUILD/bin/qjs-static-stripped" \
	"$CANDIDATE_BUILD/bin/qjs-static-stripped"
report_binary compiler "$BASE_BUILD/bin/ajo-engine-compiler" "$CANDIDATE_BUILD/bin/ajo-engine-compiler"
report_binary ajo "$BASE_BUILD/bin/ajo-engine" "$CANDIDATE_BUILD/bin/ajo-engine"
report_binary engine-stripped "$BASE_BUILD/bin/ajo-engine-stripped" "$CANDIDATE_BUILD/bin/ajo-engine-stripped"
report_binary prelude.c "$BASE_BUILD/gen/prelude.c" "$CANDIDATE_BUILD/gen/prelude.c"

if "$CANDIDATE_BUILD/build-release/qjs" --version > "$TEMP/candidate-version" 2>&1; then :
else fatal 'candidate default-on qjs did not run'
fi
grep -F '0.16.2' "$TEMP/candidate-version" >/dev/null 2>&1 ||
	fatal 'candidate qjs did not report the synthetic version'
receipt build candidate-version "$(sed -n '1p' "$TEMP/candidate-version")" text
receipt build compiler-profile pass status
receipt build ajo-parserless-profile pass status
receipt build prelude-reembedded pass status

printf '[ajo] candidate: Gate 1\n'
if (
	cd "$CANDIDATE_REPO/vendor/quickjs" || exit 1
	"$CANDIDATE_BUILD/build-release/run-test262" -c tests.conf
) > "$OUTPUT_TEMP/logs/gate1.log" 2>&1; then :
else
	tail -80 "$OUTPUT_TEMP/logs/gate1.log" >&2
	fatal 'Gate 1 runner failed'
fi
GATE1_RESULT=$(awk '/^Result:/ { result = $0 } END { if (result == "") exit 1; print result }' \
	"$OUTPUT_TEMP/logs/gate1.log") || fatal 'Gate 1 produced no result row'
case "$GATE1_RESULT" in 'Result: 0/'*) ;; *) fatal "Gate 1 failed: $GATE1_RESULT" ;; esac
receipt gate gate1 pass status
receipt gate gate1-result "$GATE1_RESULT" text
receipt gate gate1-log-sha256 "$(file_hash "$OUTPUT_TEMP/logs/gate1.log")" sha256

cat > "$TEMP/listen-probe.c" <<'EOF'
#include <arpa/inet.h>
#include <errno.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <unistd.h>
int main(void)
{
	struct sockaddr_in address = {0};
	int error, listener = socket(AF_INET, SOCK_STREAM, 0);
	if (listener < 0) return errno == EACCES || errno == EPERM ? 77 : 1;
	address.sin_family = AF_INET;
	address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
	if (bind(listener, (struct sockaddr *)&address, sizeof(address)) || listen(listener, 1)) {
		error = errno;
		close(listener);
		return error == EACCES || error == EPERM ? 77 : 1;
	}
	if (close(listener)) return 1;
	return 0;
}
EOF
if cc -std=c11 -Wall -Wextra -Werror "$TEMP/listen-probe.c" -o "$TEMP/listen-probe" \
	> "$TEMP/listen-probe-build.log" 2>&1; then :
else show_build_failure "$TEMP/listen-probe-build.log" 'listen capability probe build'
fi
if "$TEMP/listen-probe"; then
	LISTEN_ALLOWED=1
	receipt environment loopback-listen allowed status
else
	LISTEN_STATUS=$?
	[ "$LISTEN_STATUS" -eq 77 ] || fatal "listen capability probe failed with status $LISTEN_STATUS"
	LISTEN_ALLOWED=0
	receipt environment loopback-listen denied-by-environment status
fi

mkdir -p "$TEMP/artifacts"
OLD_FIXTURE="$TEMP/artifacts/fixture-old"
NEW_FIXTURE="$TEMP/artifacts/fixture-new"
if "$BASE_BUILD/bin/ajo-engine-compiler" "$REPO/tests/fixtures/p1/main.js" "$OLD_FIXTURE" \
	> "$TEMP/old-fixture-seal.log" 2>&1; then :
else show_build_failure "$TEMP/old-fixture-seal.log" 'old fixture seal'
fi
[ "$(manifest_pin "$OLD_FIXTURE/manifest.json")" = "$OLD_PIN" ] ||
	fatal 'old fixture manifest has the wrong pin'
printf '%s\n' 'true {"ready":true}' '7' > "$TEMP/fixture.expected"
if "$BASE_BUILD/bin/ajo-engine-stripped" "$OLD_FIXTURE" \
	> "$TEMP/old-fixture.stdout" 2> "$TEMP/old-fixture.stderr"; then :
else
	sed -n '1,80p' "$TEMP/old-fixture.stderr" >&2
	fatal 'old fixture did not run on the baseline runtime'
fi
[ -s "$TEMP/old-fixture.stdout" ] && [ -s "$TEMP/fixture.expected" ] &&
	cmp -s "$TEMP/fixture.expected" "$TEMP/old-fixture.stdout" ||
	fatal 'old fixture baseline stdout mismatch'
[ ! -s "$TEMP/old-fixture.stderr" ] || fatal 'old fixture baseline wrote stderr'
receipt pin old-artifact-runs-on-old pass status
if "$CANDIDATE_BUILD/bin/ajo-engine-stripped" "$OLD_FIXTURE" \
	> "$OUTPUT_TEMP/logs/old-artifact.stdout" \
	2> "$OUTPUT_TEMP/logs/old-artifact.stderr"; then
	fatal 'candidate runtime accepted the old artifact'
else
	REJECTION_STATUS=$?
fi
[ "$REJECTION_STATUS" -eq 1 ] || fatal 'old artifact rejection returned the wrong status'
[ ! -s "$OUTPUT_TEMP/logs/old-artifact.stdout" ] ||
	fatal 'old artifact rejection wrote stdout'
EXPECTED_REJECTION="[ajo] [error] artifact engine mismatch: expected $NEW_PIN"
printf '%s\n' "$EXPECTED_REJECTION" > "$TEMP/expected-rejection"
if cmp -s "$TEMP/expected-rejection" "$OUTPUT_TEMP/logs/old-artifact.stderr"; then :
else
	sed -n '1,80p' "$OUTPUT_TEMP/logs/old-artifact.stderr" >&2
	fatal 'old artifact rejection did not match the exact error'
fi
receipt pin old-artifact-rejected pass status
receipt pin rejection-exit "$REJECTION_STATUS" code
receipt pin rejection-evidence "$EXPECTED_REJECTION" text
receipt pin old-artifact-sha256 \
	"$(tree_hash "$OLD_FIXTURE" "$TEMP/old-fixture-tree")" sha256

if "$CANDIDATE_BUILD/bin/ajo-engine-compiler" "$REPO/tests/fixtures/p1/main.js" "$NEW_FIXTURE" \
	> "$TEMP/new-fixture-seal.log" 2>&1; then :
else show_build_failure "$TEMP/new-fixture-seal.log" 'new fixture reseal'
fi
[ "$(manifest_pin "$NEW_FIXTURE/manifest.json")" = "$NEW_PIN" ] ||
	fatal 'new fixture manifest has the wrong pin'
[ "$(manifest_schema "$OLD_FIXTURE/manifest.json")" = 3 ] &&
	[ "$(manifest_schema "$NEW_FIXTURE/manifest.json")" = 3 ] ||
	fatal 'engine-pin drill changed the artifact schema'
receipt pin artifact-schema unchanged-3 status
if "$CANDIDATE_BUILD/bin/ajo-engine-stripped" "$NEW_FIXTURE" \
	> "$TEMP/new-fixture.stdout" 2> "$TEMP/new-fixture.stderr"; then :
else
	sed -n '1,80p' "$TEMP/new-fixture.stderr" >&2
	fatal 'newly resealed fixture did not run'
fi
[ -s "$TEMP/new-fixture.stdout" ] && [ -s "$TEMP/fixture.expected" ] &&
	cmp -s "$TEMP/fixture.expected" "$TEMP/new-fixture.stdout" ||
	fatal 'newly resealed fixture stdout mismatch'
[ ! -s "$TEMP/new-fixture.stderr" ] || fatal 'newly resealed fixture wrote stderr'
receipt pin new-artifact-runs pass status
receipt pin new-artifact-sha256 \
	"$(tree_hash "$NEW_FIXTURE" "$TEMP/new-fixture-tree")" sha256
cp "$OLD_FIXTURE/manifest.json" "$OUTPUT_TEMP/evidence/fixture-old.manifest.json"
cp "$NEW_FIXTURE/manifest.json" "$OUTPUT_TEMP/evidence/fixture-new.manifest.json"

DEMO_OLD_ARTIFACT="$TEMP/artifacts/demo-old"
ADMIN_OLD_ARTIFACT="$TEMP/artifacts/admin-old"
DEMO_ARTIFACT="$TEMP/artifacts/demo-new"
ADMIN_ARTIFACT="$TEMP/artifacts/admin-new"
printf '[ajo] baseline: sealing demo/admin comparison artifacts\n'
if "$BASE_BUILD/bin/ajo-engine-compiler" --input "$DEMO_DESCRIPTOR" --output "$DEMO_OLD_ARTIFACT" \
	> "$OUTPUT_TEMP/logs/demo-old-seal.log" 2>&1; then :
else show_build_failure "$OUTPUT_TEMP/logs/demo-old-seal.log" 'baseline demo seal'
fi
if "$BASE_BUILD/bin/ajo-engine-compiler" --input "$ADMIN_DESCRIPTOR" --output "$ADMIN_OLD_ARTIFACT" \
	> "$OUTPUT_TEMP/logs/admin-old-seal.log" 2>&1; then :
else show_build_failure "$OUTPUT_TEMP/logs/admin-old-seal.log" 'baseline admin seal'
fi
printf '[ajo] candidate: resealing demo staging graph\n'
if "$CANDIDATE_BUILD/bin/ajo-engine-compiler" --input "$DEMO_DESCRIPTOR" --output "$DEMO_ARTIFACT" \
	> "$OUTPUT_TEMP/logs/demo-reseal.log" 2>&1; then :
else show_build_failure "$OUTPUT_TEMP/logs/demo-reseal.log" 'demo reseal'
fi
printf '[ajo] candidate: resealing admin staging graph\n'
if "$CANDIDATE_BUILD/bin/ajo-engine-compiler" --input "$ADMIN_DESCRIPTOR" --output "$ADMIN_ARTIFACT" \
	> "$OUTPUT_TEMP/logs/admin-reseal.log" 2>&1; then :
else show_build_failure "$OUTPUT_TEMP/logs/admin-reseal.log" 'admin reseal'
fi
for sealed_app in demo admin; do
	case "$sealed_app" in
	demo) sealed_old_path=$DEMO_OLD_ARTIFACT; sealed_new_path=$DEMO_ARTIFACT ;;
	admin) sealed_old_path=$ADMIN_OLD_ARTIFACT; sealed_new_path=$ADMIN_ARTIFACT ;;
	esac
	[ "$(manifest_pin "$sealed_old_path/manifest.json")" = "$OLD_PIN" ] ||
		fatal "$sealed_app baseline seal has the wrong engine pin"
	[ "$(manifest_pin "$sealed_new_path/manifest.json")" = "$NEW_PIN" ] ||
		fatal "$sealed_app reseal has the wrong engine pin"
	sealed_old_bytes=$(directory_bytes "$sealed_old_path" "$TEMP/$sealed_app-old-sizes") ||
		fatal "cannot size old $sealed_app artifact"
	sealed_new_bytes=$(directory_bytes "$sealed_new_path" "$TEMP/$sealed_app-new-sizes") ||
		fatal "cannot size new $sealed_app artifact"
	receipt reseal "$sealed_app.status" pass status
	receipt size "$sealed_app-artifact.old" "$sealed_old_bytes" bytes
	receipt size "$sealed_app-artifact.new" "$sealed_new_bytes" bytes
	receipt size "$sealed_app-artifact.delta" \
		"$((sealed_new_bytes - sealed_old_bytes))" bytes
	receipt hash "$sealed_app-artifact.old" \
		"$(tree_hash "$sealed_old_path" "$TEMP/$sealed_app-old-tree")" sha256
	receipt hash "$sealed_app-artifact.new" \
		"$(tree_hash "$sealed_new_path" "$TEMP/$sealed_app-new-tree")" sha256
	cp "$sealed_old_path/manifest.json" \
		"$OUTPUT_TEMP/evidence/$sealed_app-old.manifest.json"
	cp "$sealed_new_path/manifest.json" \
		"$OUTPUT_TEMP/evidence/$sealed_app-new.manifest.json"
done

if [ "$LISTEN_ALLOWED" -eq 1 ]; then
	DEMO_PIDFILE="$TEMP/demo.pid"
	DEMO_BASE="http://127.0.0.1:$PORT"
	if curl --max-time 0.2 -sS -o /dev/null "$DEMO_BASE/login" 2>/dev/null; then
		fatal "demo rehearsal port $PORT is already in use"
	fi
	# The child publishes its own pid before exec; shell job identity is never authoritative.
	sh -c '
		printf "%s\n" "$$" > "$1"
		export NODE_ENV=production APP_URL="$6"
		export APP_SECRET=ajo-upstream-rehearsal-test-only-secret-000000000000
		export DATABASE_PATH=rehearsal.sqlite TRUST_PROXY=false
		export HOST=127.0.0.1 PORT="$4" AJO_DATA="$5"
		exec "$2" "$3"
	' sh "$DEMO_PIDFILE" "$CANDIDATE_BUILD/bin/ajo-engine-stripped" "$DEMO_ARTIFACT" \
		"$PORT" "$DEMO_DATA" "$DEMO_BASE" > "$OUTPUT_TEMP/logs/demo-boot.log" 2>&1 &
	pid_count=0
	while [ "$pid_count" -lt 100 ]; do
		[ -s "$DEMO_PIDFILE" ] && break
		pid_count=$((pid_count + 1))
		sleep 0.05
	done
	[ -s "$DEMO_PIDFILE" ] || fatal 'demo pidfile was not written'
	DEMO_PID=$(sed -n '1p' "$DEMO_PIDFILE")
	case "$DEMO_PID" in ''|*[!0-9]*) fatal 'demo pidfile is invalid' ;; esac
	ready=0
	ready_count=0
	while [ "$ready_count" -lt 200 ]; do
		if curl --max-time 0.5 -fsS -H 'Accept: text/html' \
			-o "$TEMP/demo-login.body" "$DEMO_BASE/login" 2>/dev/null; then
			ready=1
			break
		fi
		kill -0 "$DEMO_PID" 2>/dev/null || break
		ready_count=$((ready_count + 1))
		sleep 0.05
	done
	if [ "$ready" -ne 1 ]; then
		sed -n '1,240p' "$OUTPUT_TEMP/logs/demo-boot.log" >&2
		fatal 'new-pin demo did not become ready'
	fi
	DEMO_STATUS=$(curl --max-time 5 -fsS -H 'Accept: text/html' \
		-o "$TEMP/demo-login.body" -w '%{http_code}' "$DEMO_BASE/login") ||
		fatal 'new-pin demo login probe failed'
	[ -n "$DEMO_STATUS" ] && [ "$DEMO_STATUS" = 200 ] ||
		fatal 'new-pin demo login did not return 200'
	[ -s "$TEMP/demo-login.body" ] || fatal 'new-pin demo login returned an empty body'
	receipt reseal demo-login "$DEMO_STATUS" http-status
	receipt reseal demo-login-body-sha256 "$(file_hash "$TEMP/demo-login.body")" sha256
	stop_demo
else
	receipt reseal demo-login skipped-environment-denied status
fi

REGRESSION_SUITES='smoke1.sh smoke2.sh pool.test.sh manifest.test.sh http.test.sh lifecycle.test.sh
fs.test.sh ipc.test.sh sqlite.test.sh crypto.test.sh argon2.test.sh verify.test.sh
abort.test.sh url.test.sh fetch.test.sh intl.test.sh rejection.test.sh'
REGRESSION_DIR="$CANDIDATE_REPO/scripts"
REGRESSION_LOG="$OUTPUT_TEMP/logs/regression.log"
mkdir "$REGRESSION_DIR"
cp -r "$REPO/tests" "$CANDIDATE_REPO/tests" || fatal 'cannot stage regression fixtures'
cp "$REPO/scripts/fixture.sh" "$REGRESSION_DIR/fixture.sh" || fatal 'cannot stage fixture runner'
: > "$REGRESSION_LOG"
REGRESSION_RUN=0
REGRESSION_SKIPPED=0
# Intentional splitting: this is a fixed internal list of whitespace-free suite names.
for regression_suite in $REGRESSION_SUITES; do
	regression_copy="$REGRESSION_DIR/$regression_suite"
	sed "s|^WORK=/root/ajo$|WORK=$CANDIDATE_BUILD|" \
		"$REPO/scripts/$regression_suite" > "$regression_copy" ||
		fatal "cannot stage $regression_suite"
	grep -Fqx "WORK=$CANDIDATE_BUILD" "$regression_copy" ||
		fatal "$regression_suite has no replaceable builder root"
done
sed "s|^RECORDED_PIN='$OLD_PIN'$|RECORDED_PIN='$NEW_PIN'|" \
	"$REPO/scripts/surface.test.sh" > "$REGRESSION_DIR/surface.test.sh" ||
	fatal 'cannot stage the candidate surface guard'
grep -Fqx "RECORDED_PIN='$NEW_PIN'" "$REGRESSION_DIR/surface.test.sh" ||
	fatal 'candidate surface guard has the wrong engine pin'
if [ "$LISTEN_ALLOWED" -eq 1 ]; then
	cp "$REPO/scripts/regress.sh" "$REGRESSION_DIR/regress.sh"
	if sh "$REGRESSION_DIR/regress.sh" >> "$REGRESSION_LOG" 2>&1; then :
	else
		tail -120 "$REGRESSION_LOG" >&2
		fatal 'full regression failed'
	fi
	REGRESSION_RUN=17
	receipt gate regression-mode full-17 status
else
	if sh "$REGRESSION_DIR/surface.test.sh" >> "$REGRESSION_LOG" 2>&1; then :
	else
		tail -120 "$REGRESSION_LOG" >&2
		fatal 'candidate surface guard failed'
	fi
	for regression_suite in $REGRESSION_SUITES; do
		case "$regression_suite" in
		http.test.sh|lifecycle.test.sh|fetch.test.sh)
			printf '[ajo] regression: SKIP %s (listen denied)\n' \
				"$regression_suite" >> "$REGRESSION_LOG"
			REGRESSION_SKIPPED=$((REGRESSION_SKIPPED + 1))
			continue
			;;
		esac
		printf '[ajo] regression: RUN %s\n' "$regression_suite" >> "$REGRESSION_LOG"
		if sh "$REGRESSION_DIR/$regression_suite" >> "$REGRESSION_LOG" 2>&1; then :
		else
			tail -120 "$REGRESSION_LOG" >&2
			fatal "regression failed at $regression_suite"
		fi
		REGRESSION_RUN=$((REGRESSION_RUN + 1))
	done
	[ "$REGRESSION_RUN" -eq 14 ] && [ "$REGRESSION_SKIPPED" -eq 3 ] ||
		fatal 'non-listening regression did not execute the expected 14 suites'
	receipt gate regression-mode non-listening-14 status
fi
receipt gate regression pass status
receipt gate regression-ran "$REGRESSION_RUN" count
receipt gate regression-skipped "$REGRESSION_SKIPPED" count
receipt gate regression-log-sha256 "$(file_hash "$REGRESSION_LOG")" sha256

VENDOR_HASH_AFTER=$(tree_hash "$REPO/vendor/quickjs" "$TEMP/vendor-after") ||
	fatal 'cannot rehash the real vendor tree'
PATCH_HASH_AFTER=$(tree_hash "$REPO/patches" "$TEMP/patches-after") ||
	fatal 'cannot rehash the real patch stack'
[ "$VENDOR_HASH_AFTER" = "$VENDOR_HASH_BEFORE" ] || fatal 'real vendor tree changed during rehearsal'
[ "$PATCH_HASH_AFTER" = "$PATCH_HASH_BEFORE" ] || fatal 'real patch stack changed during rehearsal'
if ! git -C "$REPO" diff --quiet -- vendor/quickjs vendor/tweetnacl patches src runtime \
	2> "$TEMP/final-diff.log"; then
	fatal 'tracked rehearsal inputs changed during rehearsal'
fi
git -C "$REPO" status --porcelain=v1 --untracked-files=all -- \
	vendor/quickjs vendor/tweetnacl patches src runtime > "$TEMP/final-scope-status" ||
	fatal 'cannot recheck scoped git status'
[ ! -s "$TEMP/final-scope-status" ] || fatal 'rehearsal inputs gained untracked files'
git -C "$REPO" status --porcelain=v1 --untracked-files=no > "$TEMP/final-status" ||
	fatal 'cannot recheck tracked git status'
[ ! -s "$TEMP/final-status" ] || fatal 'tracked worktree changed during rehearsal'
receipt integrity vendor-tree-unchanged pass status
receipt integrity patch-stack-unchanged pass status
receipt integrity scratch-cleaned-on-exit yes status
receipt deviation upstream-tag \
	'synthetic local version/edit only; no tag fetch, immutable commit verification, release-note review, or submodule update' text
receipt deviation gates \
	'Gate 2, Gate 2A, sanitizers, and Gate 3 perf/RSS are outside this synthetic task' text
receipt deviation integration \
	'uses existing kit staging graphs; admin function/backup harnesses and local OCI rebuild are not run' text
receipt deviation comparison 'binary and artifact sizes only; no wall-clock or smaps claim' text
receipt finish result pass status

mv "$OUTPUT_TEMP" "$OUTPUT" || fatal 'cannot publish rehearsal receipt'
COMPLETE=1
printf '[ajo] upstream rehearsal PASS: %s/receipt.tsv\n' "$OUTPUT"
