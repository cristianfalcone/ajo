#!/bin/sh
set -eu
export LC_ALL=C

fail() {
	printf '[ajo] [error] %s\n' "$*" >&2
	exit 1
}

log() {
	printf '[ajo] %s\n' "$*"
}

case $0 in
	*/*) script_dir=${0%/*} ;;
	*) script_dir=. ;;
esac
script_dir=$(CDPATH='' cd -- "$script_dir" && pwd -P) ||
	fail 'cannot resolve test directory'
repo_root=$(CDPATH='' cd -- "$script_dir/.." && pwd -P) ||
	fail 'cannot resolve repository root'
subject=$repo_root/inputs.sh

[ -f "$subject" ] && [ ! -L "$subject" ] && [ -x "$subject" ] ||
	fail 'inputs.sh is not an executable regular file'
for required_command in \
	awk cat chmod cp find grep ln mkdir mktemp mv rm sha256sum sort tar
do
	command -v "$required_command" >/dev/null 2>&1 ||
		fail "required command not found: $required_command"
done

umask 077
test_root=$(mktemp -d /tmp/ajo-inputs-contract.XXXXXX) ||
	fail 'cannot create test directory'
case $test_root in
	/tmp/ajo-inputs-contract.*) ;;
	*) fail 'unexpected test directory' ;;
esac

cleanup() {
	cleanup_status=$?
	trap - EXIT HUP INT TERM
	set +e
	case ${test_root:-} in
		/tmp/ajo-inputs-contract.*)
			chmod -R u+rwX -- "$test_root" || cleanup_status=1
			rm -rf -- "$test_root" || cleanup_status=1
			;;
		*)
			printf '%s\n' \
				'[ajo] [error] refusing to remove an unexpected test directory' >&2
			cleanup_status=1
			;;
	esac
	exit "$cleanup_status"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

cache_target=$test_root/cache-target
cache_link=$test_root/cache-link
stdout_file=$test_root/stdout
stderr_file=$test_root/stderr
mkdir "$cache_target"
ln -s "$cache_target" "$cache_link"

set +e
"$subject" verify --cache "$cache_link" \
	>"$stdout_file" 2>"$stderr_file"
status=$?
set -e

[ "$status" -eq 1 ] || fail "unsafe cache: expected status 1, got $status"
[ ! -s "$stdout_file" ] || fail 'unsafe cache: unexpected stdout'
grep -Eq '^\[ajo\] \[error\] ' "$stderr_file" ||
	fail 'unsafe cache: missing prefixed diagnostic'
[ -d "$cache_target" ] && [ ! -e "$cache_target/objects" ] ||
	fail 'unsafe cache: target was modified'
log 'unsafe cache passed'

: >"$stdout_file"
: >"$stderr_file"
set +e
"$subject" verify --cache / >"$stdout_file" 2>"$stderr_file"
status=$?
set -e

[ "$status" -eq 1 ] || fail "root cache: expected status 1, got $status"
[ ! -s "$stdout_file" ] || fail 'root cache: unexpected stdout'
grep -Fqx \
	'[ajo] [error] cache path must not be the filesystem root' \
	"$stderr_file" ||
	fail 'root cache: missing exact diagnostic'
log 'root cache passed'

: >"$stdout_file"
: >"$stderr_file"
set +e
"$subject" materialize digitalocean \
	--cache "$cache_target" \
	--root / \
	>"$stdout_file" 2>"$stderr_file"
status=$?
set -e

[ "$status" -eq 1 ] ||
	fail "root materialization: expected status 1, got $status"
[ ! -s "$stdout_file" ] ||
	fail 'root materialization: unexpected stdout'
grep -Fqx \
	'[ajo] [error] materialization root must not be the filesystem root' \
	"$stderr_file" ||
	fail 'root materialization: missing exact diagnostic'
log 'root materialization passed'

historical_repo=$test_root/historical-repo
bundle_root=$test_root/bundle-root
historical_bundle=$test_root/historical.bundle
mkdir -p "$historical_repo" "$bundle_root/objects/sha256"
cp "$subject" "$historical_repo/inputs.sh"
cp "$repo_root/inputs.conf" "$historical_repo/inputs.conf"
chmod +x "$historical_repo/inputs.sh"

# Build historical metadata from the then-current reviewed configuration. The
# intentionally absent blobs stop this focused test after policy and lock.
# shellcheck source=/dev/null
. "$repo_root/inputs.conf"
{
	printf 'format\tajo.inputs.policy/v1\n'
	printf 'alpine_release\t%s\n' "$ALPINE_RELEASE"
	printf 'alpine_mirror\t%s\n' "$ALPINE_MIRROR"
	printf 'alpine_arch\t%s\n' "$ALPINE_ARCH"
	printf 'release_key_url\t%s\n' "$ALPINE_RELEASE_KEY_URL"
	printf 'release_key_fingerprint\t%s\n' \
		"$ALPINE_RELEASE_KEY_FINGERPRINT"
	printf 'release_key_sha256\t%s\n' "$ALPINE_RELEASE_KEY_SHA256"
	printf 'apk_key_file\t%s\n' "$ALPINE_APK_KEY_FILE"
	printf 'apk_key_id\t%s\n' "$ALPINE_APK_KEY_ID"
	printf 'apk_key_url\t%s\n' "$ALPINE_APK_KEY_URL"
	printf 'apk_key_sha256\t%s\n' "$ALPINE_APK_KEY_SHA256"
	printf 'base_sha256\t%s\n' "$ALPINE_BASE_SHA256"
	printf 'base_sha512\t%s\n' "$ALPINE_BASE_SHA512"
	printf 'base_size\t%s\n' "$ALPINE_BASE_SIZE"
	printf '%s\n' "$AJO_INPUT_ROOTS" |
		awk 'NF { print $1 }' |
		LC_ALL=C sort |
		awk '{ print "root\t" $0 }'
} > "$bundle_root/policy.tsv"
cp "$repo_root/inputs.lock" "$bundle_root/inputs.lock"

lock_sha=$(sha256sum "$bundle_root/inputs.lock")
lock_sha=${lock_sha%% *}
policy_sha=$(sha256sum "$bundle_root/policy.tsv")
policy_sha=${policy_sha%% *}
{
	printf 'format\tajo.inputs.bundle/v1\n'
	printf 'inputs_lock_sha256\t%s\n' "$lock_sha"
	printf 'policy_sha256\t%s\n' "$policy_sha"
	printf 'object_count\t0\n'
	printf 'object_bytes\t0\n'
	printf 'result\tpass\n'
} > "$bundle_root/bundle.tsv"
find "$bundle_root" -type f -exec chmod 0444 {} \;
find "$bundle_root" -type d -exec chmod 0555 {} \;
tar \
	--sort=name \
	--format=gnu \
	--numeric-owner \
	--owner=0 \
	--group=0 \
	--mode='a-w,a+rX' \
	--mtime='@0' \
	-C "$bundle_root" \
	-cf "$historical_bundle" .

# A later local selection must not be evaluated while reading a sealed bundle.
config_sentinel=$test_root/config-was-sourced
cat > "$historical_repo/inputs.conf" <<EOF
printf '%s\n' sourced > '$config_sentinel'
exit 99
EOF
historical_sha=$(sha256sum "$historical_bundle")
historical_sha=${historical_sha%% *}

: >"$stdout_file"
: >"$stderr_file"
set +e
"$historical_repo/inputs.sh" verify-bundle "$historical_bundle" \
	--sha256 "$historical_sha" \
	>"$stdout_file" 2>"$stderr_file"
status=$?
set -e

[ "$status" -eq 1 ] ||
	fail "historical bundle: expected status 1, got $status"
[ ! -s "$stdout_file" ] ||
	fail 'historical bundle: unexpected stdout'
[ ! -e "$config_sentinel" ] ||
	fail 'historical bundle: current inputs.conf was evaluated'
if ! grep -Fqx \
	'[ajo] [error] inputs.bundle member inventory does not match inputs.lock' \
	"$stderr_file"
then
	while IFS= read -r diagnostic || [ -n "$diagnostic" ]; do
		printf '[ajo] [error] historical bundle stderr: %s\n' \
			"$diagnostic" >&2
	done < "$stderr_file"
	fail 'historical bundle: current inputs.conf replaced its sealed policy'
fi
log 'historical bundle policy passed'
