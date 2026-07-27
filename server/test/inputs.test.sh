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

# inputs.conf is the reviewed surface and inputs.lock is the closure sealed from
# it, but the only code that compares them is validate_lock inside inputs.sh,
# which needs root, gpg, chroot and a populated cache. Nobody runs that while
# editing, so inputs.conf can be changed and every gate stays green against a
# lock that no longer describes it. The agreement is pure text; this re-derives
# the same relation validate_lock encodes so the static gate can hold it.
#
# Two things legitimately differ. ALPINE_BASE_SHA512 has no counterpart in the
# lock: the lock's sha512 row carries the sha256 of the published .sha512 file
# so that file can be rebuilt from the cache, while the release digest itself is
# checked against the downloaded artifact. And the package rows are the full
# transitive closure, so the reviewed roots are a subset of them, not their
# equal; only the root rows are the reviewed set exactly.
agreement_roots=$test_root/agreement-roots
agreement_report=$test_root/agreement-report

# Status 1 means the two disagree and the report names the fields; status 2
# means the comparison could not be made at all, which is a harness fault and
# must never be read as agreement.
lock_agreement() {
	agreement_conf=$1
	agreement_lock=$2
	(
		# The reviewed surface is shell, so it is read as shell, the way
		# inputs.sh reads it. The subshell is what keeps a deliberately
		# mutated copy from reaching the next case.
		# shellcheck source=/dev/null
		. "$agreement_conf"
		branch=${ALPINE_RELEASE%.*}
		base_file=alpine-minirootfs-$ALPINE_RELEASE-$ALPINE_ARCH.tar.gz
		release_dir=$ALPINE_MIRROR/v$branch/releases/$ALPINE_ARCH
		printf '%s\n' "$AJO_INPUT_ROOTS" |
			awk 'NF { print $1 }' |
			LC_ALL=C sort > "$agreement_roots" || exit 2
		[ -s "$agreement_roots" ] || exit 2
		awk -F '\t' \
			-v roots="$agreement_roots" \
			-v release="$ALPINE_RELEASE" \
			-v branch="$branch" \
			-v arch="$ALPINE_ARCH" \
			-v mirror="$ALPINE_MIRROR" \
			-v base_file="$base_file" \
			-v base_sha256="$ALPINE_BASE_SHA256" \
			-v base_size="$ALPINE_BASE_SIZE" \
			-v release_dir="$release_dir" \
			-v release_key_url="$ALPINE_RELEASE_KEY_URL" \
			-v release_key_fingerprint="$ALPINE_RELEASE_KEY_FINGERPRINT" \
			-v release_key_sha256="$ALPINE_RELEASE_KEY_SHA256" \
			-v apk_key_file="$ALPINE_APK_KEY_FILE" \
			-v apk_key_id="$ALPINE_APK_KEY_ID" \
			-v apk_key_url="$ALPINE_APK_KEY_URL" \
			-v apk_key_sha256="$ALPINE_APK_KEY_SHA256" '
			function disagree(field) {
				print field
				bad = 1
			}
			BEGIN {
				while ((getline reviewed_root < roots) > 0)
					reviewed[reviewed_root] = 1
				close(roots)
			}
			{
				rows[$1]++
				# Three row types carry a subtype, and counting
				# only the type leaves a hole a duplicate walks
				# through: two `trust apk` rows and no
				# `trust release` row still totals two, and the
				# release arm below then never runs, so the
				# fingerprint, URL and digest go unasserted.
				if ($1 == "trust" || $1 == "checksum" ||
					$1 == "repository")
					subtypes[$1 SUBSEP $2]++
			}
			$1 == "target" {
				if ($4 != release)
					disagree("target.release")
				if ($5 != branch)
					disagree("target.branch")
				if ($6 != arch)
					disagree("target.arch")
				next
			}
			$1 == "base" {
				if ($2 != base_file)
					disagree("base.file")
				if ($3 != release_dir "/" base_file)
					disagree("base.url")
				if ($4 != base_sha256)
					disagree("base.sha256")
				if ($5 != base_size)
					disagree("base.size")
				next
			}
			$1 == "checksum" {
				if ($3 != base_file "." $2)
					disagree("checksum.file")
				if ($4 != release_dir "/" base_file "." $2)
					disagree("checksum.url")
				next
			}
			$1 == "signature" {
				if ($2 != base_file ".asc")
					disagree("signature.file")
				if ($3 != release_dir "/" base_file ".asc")
					disagree("signature.url")
				next
			}
			$1 == "trust" && $2 == "apk" {
				if ($3 != apk_key_id)
					disagree("trust.apk.id")
				if ($4 != apk_key_file)
					disagree("trust.apk.file")
				if ($5 != apk_key_url)
					disagree("trust.apk.url")
				if ($6 != apk_key_sha256)
					disagree("trust.apk.sha256")
				next
			}
			$1 == "trust" && $2 == "release" {
				if ($3 != release_key_fingerprint)
					disagree("trust.release.fingerprint")
				if ($5 != release_key_url)
					disagree("trust.release.url")
				if ($6 != release_key_sha256)
					disagree("trust.release.sha256")
				next
			}
			$1 == "repository" {
				if ($3 != mirror "/v" branch "/" $2 "/" arch)
					disagree("repository.url")
				if ($7 != apk_key_id)
					disagree("repository.key")
				next
			}
			$1 == "root" {
				if (!($2 in reviewed))
					disagree("root.unreviewed " $2)
				locked[$2] = 1
				root_version[$2] = $3
				next
			}
			$1 == "package" {
				# One example is a diagnostic. A changed branch or
				# mirror would otherwise name the whole closure and
				# bury everything else in the report.
				if ($7 != mirror "/v" branch "/" $2 "/" arch "/" $6 &&
				    !reported_package_url++)
					disagree("package.url " $3)
				package_version[$3] = $4
				next
			}
			$1 == "toolchain" {
				if ($4 != arch)
					disagree("toolchain.arch")
				next
			}
			END {
				# Every check above is vacuously true for a row that
				# is simply absent, and cardinality is enforced only
				# inside inputs.sh. Without this a truncated lock
				# would read as perfect agreement.
				if (rows["target"] != 1 || rows["base"] != 1 ||
				    rows["signature"] != 1 ||
				    rows["toolchain"] != 1)
					disagree("lock.rows")
				if (subtypes["trust" SUBSEP "apk"] != 1 ||
				    subtypes["trust" SUBSEP "release"] != 1)
					disagree("lock.trust")
				if (subtypes["checksum" SUBSEP "sha256"] != 1 ||
				    subtypes["checksum" SUBSEP "sha512"] != 1)
					disagree("lock.checksum")
				if (subtypes["repository" SUBSEP "main"] != 1 ||
				    subtypes["repository" SUBSEP "community"] != 1)
					disagree("lock.repository")
				for (name in reviewed) {
					if (!(name in locked)) {
						disagree("root.missing " name)
						continue
					}
					if (!(name in package_version)) {
						disagree("root.unpackaged " name)
						continue
					}
					if (package_version[name] != root_version[name])
						disagree("root.version " name)
				}
				exit bad ? 1 : 0
			}
		' "$agreement_lock"
	)
}

: >"$agreement_report"
set +e
lock_agreement "$repo_root/inputs.conf" "$repo_root/inputs.lock" \
	>"$agreement_report" 2>&1
status=$?
set -e

if [ "$status" -ne 0 ] || [ -s "$agreement_report" ]; then
	while IFS= read -r disagreement || [ -n "$disagreement" ]; do
		printf '[ajo] [error] lock agreement: %s\n' "$disagreement" >&2
	done < "$agreement_report"
	fail "lock agreement: expected agreement, got status $status"
fi
log 'lock agreement passed'

# The mistake this exists to catch: the reviewed release moves and the lock is
# not re-sealed. It is invisible today because everything derived from the
# release is spelled out in the lock rather than recomputed from it.
release_mutant=$test_root/release-mutant.conf
cp "$repo_root/inputs.conf" "$release_mutant"
cat >> "$release_mutant" <<'EOF'
ALPINE_RELEASE='3.25.0'
EOF

: >"$agreement_report"
set +e
lock_agreement "$release_mutant" "$repo_root/inputs.lock" \
	>"$agreement_report" 2>&1
status=$?
set -e

[ "$status" -eq 1 ] || fail "stale release: expected status 1, got $status"
for expected_disagreement in \
	target.release target.branch base.file base.url checksum.file \
	checksum.url signature.file signature.url repository.url
do
	grep -Fqx "$expected_disagreement" "$agreement_report" ||
		fail "stale release: $expected_disagreement was not reported"
done
log 'stale release passed'

# The other half of the same mistake: a package is added to the reviewed set
# and the closure still predates it.
roots_mutant=$test_root/roots-mutant.conf
cp "$repo_root/inputs.conf" "$roots_mutant"
cat >> "$roots_mutant" <<'EOF'
AJO_INPUT_ROOTS="$AJO_INPUT_ROOTS
chrony"
EOF

: >"$agreement_report"
set +e
lock_agreement "$roots_mutant" "$repo_root/inputs.lock" \
	>"$agreement_report" 2>&1
status=$?
set -e

[ "$status" -eq 1 ] || fail "unlocked root: expected status 1, got $status"
grep -Fqx 'root.missing chrony' "$agreement_report" ||
	fail 'unlocked root: the added package was not reported as unlocked'
log 'unlocked root passed'

# The subset relation has to bite from the lock side too: a reviewed root whose
# package row is gone is not merely a smaller closure, it is an image that
# cannot contain what was reviewed.
closure_mutant=$test_root/closure-mutant.lock
awk -F '\t' '!($1 == "package" && $3 == "doas")' \
	"$repo_root/inputs.lock" > "$closure_mutant"

: >"$agreement_report"
set +e
lock_agreement "$repo_root/inputs.conf" "$closure_mutant" \
	>"$agreement_report" 2>&1
status=$?
set -e

[ "$status" -eq 1 ] ||
	fail "incomplete closure: expected status 1, got $status"
grep -Fqx 'root.unpackaged doas' "$agreement_report" ||
	fail 'incomplete closure: the dropped package was not reported'
log 'incomplete closure passed'

# A duplicate is not a truncation and the row total cannot tell them apart. With
# the release row replaced by a second apk row, the release arm above never runs
# and the three release-key fields become entirely unasserted — the failure is
# silence, which is the worst shape for this particular check to take.
trust_mutant=$test_root/trust-mutant.lock
awk -F '\t' '
	$1 == "trust" && $2 == "apk" { apk = $0 }
	$1 == "trust" && $2 == "release" { print apk; next }
	{ print }
' "$repo_root/inputs.lock" > "$trust_mutant"

: >"$agreement_report"
set +e
lock_agreement "$repo_root/inputs.conf" "$trust_mutant" \
	>"$agreement_report" 2>&1
status=$?
set -e

[ "$status" -eq 1 ] || fail "substituted trust row: expected status 1, got $status"
grep -Fqx 'lock.trust' "$agreement_report" ||
	fail 'substituted trust row: the missing release key was not reported'
log 'substituted trust row passed'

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
