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
	awk cat chmod chown cmp cp cut find grep head id ln mkdir mktemp mv \
	rm rmdir sha256sum sort stat tar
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

# A cache anyone can write is a cache whose objects can be replaced between the
# moment they are verified and the moment they are read, so the mode is part of
# the integrity claim rather than hygiene. It is asserted through the CLI because
# the root is inspected exactly once per invocation and never again.
writable_cache=$test_root/writable-cache
mkdir "$writable_cache"
chmod 0777 "$writable_cache"

: >"$stdout_file"
: >"$stderr_file"
set +e
"$subject" verify --cache "$writable_cache" >"$stdout_file" 2>"$stderr_file"
status=$?
set -e

[ "$status" -eq 1 ] || fail "writable cache: expected status 1, got $status"
[ ! -s "$stdout_file" ] || fail 'writable cache: unexpected stdout'
grep -Fqx \
	'[ajo] [error] cache directory must not be group/world-writable' \
	"$stderr_file" ||
	fail 'writable cache: missing exact diagnostic'
log 'writable cache passed'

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

# Everything above reads text. The cache is where the lock stops being a promise:
# the build consumes whatever bytes sit at the path a digest names, so an object
# that does not match its name is a substituted input that every other gate in
# this repository still reports as sealed. The functions that decide it sit
# behind subcommands needing root, a network fetch and a populated cache, so they
# are lifted out of the subject the way test/build.test.sh lifts the sealed image
# library: cut at the dispatch, sourced into a subshell, called directly.
inputs_library=$test_root/inputs-library.sh
awk '
	$0 == "case $0 in" { found = 1; exit }
	{ print }
	END { exit found ? 0 : 1 }
' "$subject" > "$inputs_library" ||
	fail 'cannot load the sealed inputs function library'

cas_cache=$test_root/cas-cache
cas_work=$test_root/cas-work
mkdir -p "$cas_cache" "$cas_work"

run_inputs_function() {
	inputs_function=$1
	shift
	(
		# shellcheck source=/dev/null
		. "$inputs_library"
		# Consumed by the sourced library, not by this file.
		# shellcheck disable=SC2034
		cache_dir=$cas_cache
		# shellcheck disable=SC2034
		work_dir=$cas_work
		"$inputs_function" "$@"
	)
}

# A lookup by name only means something after the objects have been proven, which
# is the order the subject itself uses, so the two run in one subshell.
run_verified_lookup() {
	(
		# shellcheck source=/dev/null
		. "$inputs_library"
		# shellcheck disable=SC2034
		cache_dir=$cas_cache
		# shellcheck disable=SC2034
		work_dir=$cas_work
		verify_objects
		locked_blob_path "$@"
	)
}

# The exact line, not a nonzero status. Two of the cases below fail on size where
# they could just as easily have failed on digest, and one fails on digest where
# a weakened check would have failed on size; only the reason separates them, and
# a rejection for the wrong reason rejects nothing.
expect_rejection() {
	rejection_name=$1
	rejection_reason=$2
	shift 2
	: >"$stdout_file"
	: >"$stderr_file"
	set +e
	"$@" >"$stdout_file" 2>"$stderr_file"
	rejection_status=$?
	set -e
	[ "$rejection_status" -eq 1 ] ||
		fail "$rejection_name: expected status 1, got $rejection_status"
	[ ! -s "$stdout_file" ] ||
		fail "$rejection_name: unexpected stdout"
	grep -Fqx "[ajo] [error] $rejection_reason" "$stderr_file" ||
		fail "$rejection_name: missing exact diagnostic: $rejection_reason"
	log "$rejection_name passed"
}

expect_acceptance() {
	acceptance_name=$1
	shift
	: >"$stdout_file"
	: >"$stderr_file"
	set +e
	"$@" >"$stdout_file" 2>"$stderr_file"
	acceptance_status=$?
	set -e
	[ "$acceptance_status" -eq 0 ] || {
		while IFS= read -r acceptance_line || [ -n "$acceptance_line" ]; do
			printf '[ajo] [error] %s: %s\n' \
				"$acceptance_name" "$acceptance_line" >&2
		done < "$stderr_file"
		fail "$acceptance_name: expected status 0, got $acceptance_status"
	}
}

# verify_objects snapshots what it verified into the work directory, and a
# snapshot left over from an earlier case would be re-verified rather than
# re-taken, so each case that runs it gets its own.
new_cas_work() {
	cas_work=$test_root/cas-work-$1
	mkdir -p "$cas_work/state"
	printf '%s\t%s\t%s\t%s\t%s\n' base minirootfs input.tar.gz \
		"$cas_sha" "$cas_size" > "$cas_work/state/blobs.tsv"
}

place_object() {
	object_destination=$1
	rm -f -- "$object_destination" ||
		fail 'cannot replace a cache object fixture'
	cp "$2" "$object_destination" ||
		fail 'cannot install a cache object fixture'
	chmod 0444 "$object_destination" ||
		fail 'cannot seal a cache object fixture'
}

cas_source=$test_root/cas-source
printf 'sealed alpine input\n' > "$cas_source"
cas_sha=$(sha256sum "$cas_source")
cas_sha=${cas_sha%% *}
cas_size=$(stat -c '%s' "$cas_source")
# The layout rule comes from the subject rather than from a second copy of it
# here: if object_path ever moves the buckets, these fixtures move with it.
cas_object=$(run_inputs_function object_path "$cas_sha") ||
	fail 'cannot derive a cache object path'
cas_bucket=${cas_object%/*}
mkdir -p "$cas_bucket"
place_object "$cas_object" "$cas_source"
new_cas_work fixture

expect_acceptance 'sealed cache object' \
	run_inputs_function verify_blob "$cas_object" "$cas_sha" "$cas_size"
[ ! -s "$stdout_file" ] ||
	fail 'sealed cache object: unexpected stdout'
log 'sealed cache object accepted'

# Content addressing stated as its own failure: same name, same length, different
# bytes. This is the one an attacker gets to choose, and a digest comparison
# weakened to a size comparison would pass it without a word.
cas_substituted=$test_root/cas-substituted
printf 'SEALED ALPINE INPUT\n' > "$cas_substituted"
[ "$(stat -c '%s' "$cas_substituted")" = "$cas_size" ] ||
	fail 'substituted fixture is not the length of the sealed object'
place_object "$cas_object" "$cas_substituted"
expect_rejection 'substituted cache object' \
	'cache object digest does not match the lock' \
	run_inputs_function verify_blob "$cas_object" "$cas_sha" "$cas_size"

# A download that died halfway leaves a file whose name is still correct. Size is
# compared before the digest, so both of these must name size: a digest
# diagnostic here would mean the cheap check no longer runs.
cas_truncated=$test_root/cas-truncated
head -c $((cas_size - 1)) "$cas_source" > "$cas_truncated"
place_object "$cas_object" "$cas_truncated"
expect_rejection 'truncated cache object' \
	'cache object size does not match the lock' \
	run_inputs_function verify_blob "$cas_object" "$cas_sha" "$cas_size"

cas_empty=$test_root/cas-empty
: > "$cas_empty"
place_object "$cas_object" "$cas_empty"
expect_rejection 'empty cache object' \
	'cache object size does not match the lock' \
	run_inputs_function verify_blob "$cas_object" "$cas_sha" "$cas_size"

# The content is right and the length is right; only the type is wrong. A symlink
# is how a bucket full of correct-looking objects can still read a file that
# something else owns and can rewrite after the digest was taken, so `-f` alone
# accepts it and only the explicit `! -L` refuses.
rm -f -- "$cas_object"
ln -s "$cas_source" "$cas_object"
expect_rejection 'symbolic link in place of a cache object' \
	'required cache object is unavailable' \
	run_inputs_function verify_blob "$cas_object" "$cas_sha" "$cas_size"

# A symlink is not the only wrong thing that can occupy an object path. A
# directory answers `-e`, so a type gate relaxed that far lets one through to the
# size comparison and the run dies reporting a size mismatch for something that
# was never an object at all. The status is the same and the reason is not, and
# the reason is the only part that says what is really in the cache.
rm -f -- "$cas_object"
mkdir "$cas_object"
expect_rejection 'directory in place of a cache object' \
	'required cache object is unavailable' \
	run_inputs_function verify_blob "$cas_object" "$cas_sha" "$cas_size"
rmdir "$cas_object"
place_object "$cas_object" "$cas_source"

# The digest is the only thing that decides where a read lands, so a lock row
# whose digest field is not a digest must not be turned into a path at all.
expect_rejection 'cache object name that is not a digest' \
	'cache object digest is invalid' \
	run_inputs_function object_path ../../../etc/passwd

chmod 0707 "$cas_bucket"
expect_rejection 'world-writable object bucket' \
	'cache object directory is group/world-writable' \
	run_inputs_function validate_cas_dir "$cas_bucket"
chmod 0700 "$cas_bucket"

cas_elsewhere=$test_root/cas-elsewhere
cas_linked_bucket=$test_root/cas-linked-bucket
mkdir "$cas_elsewhere"
ln -s "$cas_elsewhere" "$cas_linked_bucket"
expect_rejection 'symbolic link in place of an object bucket' \
	'cache object directory is unsafe' \
	run_inputs_function validate_cas_dir "$cas_linked_bucket"

# Ownership needs a directory this user does not own, and creating one needs the
# root this suite deliberately does not have, so the fixture is a directory the
# system already owns. It is only ever inspected. A runner that owns /usr is
# running as root, and the case is skipped out loud rather than passing on a
# comparison that cannot fail.
foreign_dir=/usr
foreign_owner=$(stat -c '%u' "$foreign_dir") ||
	fail 'cannot inspect the foreign directory fixture'
if [ "$foreign_owner" = "$(id -u)" ]; then
	log "foreign-owned object directory skipped: this user owns $foreign_dir"
else
	expect_rejection 'foreign-owned object directory' \
		'cache object directory has an unexpected owner' \
		run_inputs_function validate_cas_dir "$foreign_dir"
fi

# Everything downstream reads the snapshot, not the cache. If the snapshot were
# not a byte copy of what was verified, verification would be a statement about
# one file and the build a statement about another.
new_cas_work accept
expect_acceptance 'verified object snapshot' run_inputs_function verify_objects
cas_snapshot=$cas_work/objects/sha256/$cas_sha
[ -f "$cas_snapshot" ] && [ ! -L "$cas_snapshot" ] ||
	fail 'verified object snapshot was not taken'
cmp -s "$cas_snapshot" "$cas_source" ||
	fail 'verified object snapshot is not the object that was verified'
[ "$(stat -c '%a' "$cas_snapshot")" = 400 ] ||
	fail 'verified object snapshot is writable'
log 'verified object snapshot passed'

new_cas_work writable
chmod 0644 "$cas_object"
expect_rejection 'writable cache object' \
	'cache object must be read-only' \
	run_inputs_function verify_objects
chmod 0444 "$cas_object"

# What locked_blob_path returns, before what it refuses. This function decides
# WHICH BYTES every release check runs against -- the minirootfs, its signature,
# both published checksums, the GPG trust root -- so a resolver that answers with
# a path built from the wrong lock field, or one that answers before the objects
# were verified, is not caught by any rejection case. It has to be watched
# accepting, and the answer compared against the object the digest names.
new_cas_work resolves
expect_acceptance 'locked blob resolves' \
	run_verified_lookup base minirootfs
resolved_blob=$(run_verified_lookup base minirootfs) ||
	fail 'cannot resolve the locked blob path'
# Checked by property rather than by restating the layout: the answer has to be
# the verified snapshot -- inside the work directory, not the cache the build
# never gets to trust directly -- and it has to hold the bytes the lock's digest
# names. A resolver reading the size field instead of the digest builds a path
# that satisfies neither.
case $resolved_blob in
	"$cas_work"/*) ;;
	*) fail "locked_blob_path answered outside the verified work directory: $resolved_blob" ;;
esac
[ -f "$resolved_blob" ] && [ ! -L "$resolved_blob" ] ||
	fail "locked_blob_path answered with something that is not a regular file: $resolved_blob"
resolved_digest=$(sha256sum "$resolved_blob") ||
	fail 'cannot digest what locked_blob_path answered'
[ "${resolved_digest%% *}" = "$cas_sha" ] ||
	fail 'locked_blob_path answered with a path holding other bytes'

# Two rows claiming to be the same artifact with different digests. Both objects
# verify, because each matches its own name, so nothing earlier can tell that the
# lock disagrees with itself; a resolver that took the first match would hand the
# build whichever row happened to be written first.
cas_rival=$test_root/cas-rival
printf 'rival alpine input\n' > "$cas_rival"
cas_rival_sha=$(sha256sum "$cas_rival")
cas_rival_sha=${cas_rival_sha%% *}
cas_rival_size=$(stat -c '%s' "$cas_rival")
cas_rival_object=$(run_inputs_function object_path "$cas_rival_sha") ||
	fail 'cannot derive the rival cache object path'
mkdir -p "${cas_rival_object%/*}"
cp "$cas_rival" "$cas_rival_object"
chmod 0444 "$cas_rival_object"
new_cas_work ambiguous
printf '%s\t%s\t%s\t%s\t%s\n' base minirootfs rival.tar.gz \
	"$cas_rival_sha" "$cas_rival_size" >> "$cas_work/state/blobs.tsv"
expect_rejection 'ambiguous locked blob' \
	'inputs lock has an unresolved blob' \
	run_verified_lookup base minirootfs

# Sealing is what makes a cache safe to keep between runs, and create-only is the
# whole of that guarantee: an object already at a name is verified, never
# rewritten. Sealing writes, so it gets a cache of its own.
cas_cache=$test_root/cas-seal-cache
mkdir "$cas_cache"
expect_acceptance 'create-only seal' \
	run_inputs_function seal_blob "$cas_source" "$cas_sha" "$cas_size"
cas_sealed=$(run_inputs_function object_path "$cas_sha") ||
	fail 'cannot derive the sealed cache object path'
[ "$(stat -c '%a' "$cas_sealed")" = 444 ] ||
	fail 'create-only seal: the sealed object is writable'
cas_sealed_identity=$(stat -c '%d:%i' "$cas_sealed") ||
	fail 'cannot identify the sealed cache object'
expect_acceptance 'idempotent seal' \
	run_inputs_function seal_blob "$cas_source" "$cas_sha" "$cas_size"
[ "$(stat -c '%d:%i' "$cas_sealed")" = "$cas_sealed_identity" ] ||
	fail 'idempotent seal: the sealed object was replaced'
log 'create-only seal passed'

# Sealing and verifying are two halves of one lifecycle and the build runs them
# in this order, but nothing above ever ran the second over a cache the first
# produced. Composing them is what puts the directories ensure_cas_dir creates
# under assertion without restating the rule here: verify_objects already refuses
# a group/world-writable bucket, so a seal that leaves one behind is rejected by
# the very next step rather than sealing into a cache anyone can rewrite.
new_cas_work sealed
expect_acceptance 'sealed cache verifies' run_inputs_function verify_objects
log 'sealed cache verifies passed'

# The other half of that hardening is the owner, and it cannot be reached the way
# validate_cas_dir's was. That one only inspects, so /usr does as a fixture;
# ensure_cas_dir hardens before it inspects, and chmod on a directory this user
# does not own fails first with a different diagnostic entirely. Only root can
# both build a foreign-owned directory and get past the chmod, so a runner
# without it is told the case did not run instead of being handed a comparison
# that cannot fail.
foreign_seal_target=$test_root/foreign-seal-target
if [ "$(id -u)" -ne 0 ]; then
	log 'foreign-owned seal target skipped: building one needs root'
else
	mkdir "$foreign_seal_target"
	chown 65534 "$foreign_seal_target" ||
		fail 'cannot install the foreign-owned seal target fixture'
	[ "$(stat -c '%u' "$foreign_seal_target")" != "$(id -u)" ] ||
		fail 'foreign-owned seal target fixture is owned by this user'
	expect_rejection 'foreign-owned seal target' \
		'cache object directory has an unexpected owner' \
		run_inputs_function ensure_cas_dir "$foreign_seal_target"
fi

# The same name holding different bytes, sealed with the content the lock says
# belongs there. Refusing is the point and so is what survives the refusal: the
# object that was already on disk. Rewriting it would turn a cache somebody
# tampered with into a cache that looks correct on the next run.
place_object "$cas_sealed" "$cas_substituted"
expect_rejection 'seal over a different object' \
	'cache object digest does not match the lock' \
	run_inputs_function seal_blob "$cas_source" "$cas_sha" "$cas_size"
cmp -s "$cas_sealed" "$cas_substituted" ||
	fail 'seal over a different object: the existing object was rewritten'
# The refusal has two chances to happen -- the check above the staging, and the
# link that declines to clobber -- so removing the first one still refuses, only
# after copying the source into the cache first. Nothing invokes the script's
# EXIT trap here, which is what makes that staged temporary visible at all.
[ -z "$(find "$cas_cache" -maxdepth 1 -name '.ajo-object.*' -print)" ] ||
	fail 'seal over a different object: bytes were staged before the refusal'

# The write path needs its own guard, because sealing through a symlinked bucket
# would put the object wherever the link points and the cache the caller
# validated would never see it.
rm -rf -- "$cas_cache/objects"
mkdir "$cas_cache/objects"
ln -s "$cas_elsewhere" "$cas_cache/objects/sha256"
expect_rejection 'seal through a symbolic link' \
	'cache object directory is unsafe' \
	run_inputs_function seal_blob "$cas_source" "$cas_sha" "$cas_size"
[ -z "$(find "$cas_elsewhere" -mindepth 1 -print)" ] ||
	fail 'seal through a symbolic link: an object escaped the cache'

# The published checksum file is what lets the release digest be checked against
# something Alpine wrote rather than against itself, so its entire job is a
# binding between one digest and one filename. A binding has three ways to break
# and all three are below: the right digest about the wrong file, the RIGHT file
# with the wrong digest, and nothing at all. The middle one is the reason this
# function exists -- it is the corroboration, so a version that only checks the
# filename corroborates nothing.
cas_checksum=$test_root/cas-checksum
printf '%s  %s\n' "$cas_sha" input.tar.gz > "$cas_checksum"
expect_acceptance 'published checksum' \
	run_inputs_function verify_published_checksum "$cas_checksum" sha256 \
	"$cas_sha" input.tar.gz
log 'published checksum accepted'

printf '%s  %s\n' "$cas_sha" other.tar.gz > "$cas_checksum"
expect_rejection 'published checksum names another file' \
	'published sha256 checksum is invalid' \
	run_inputs_function verify_published_checksum "$cas_checksum" sha256 \
	"$cas_sha" input.tar.gz

printf '%s  %s\n' "$cas_rival_sha" input.tar.gz > "$cas_checksum"
expect_rejection 'published checksum states another digest' \
	'published sha256 checksum is invalid' \
	run_inputs_function verify_published_checksum "$cas_checksum" sha256 \
	"$cas_sha" input.tar.gz

: > "$cas_checksum"
expect_rejection 'empty published checksum' \
	'published sha256 checksum is invalid' \
	run_inputs_function verify_published_checksum "$cas_checksum" sha256 \
	"$cas_sha" input.tar.gz

# The shape of the line is part of the binding too. sha256sum writes exactly two
# fields, so a third one means this was not written by the tool whose output the
# file claims to be. A parser that stops caring once it has matched a digest and
# a name reads `DIGEST  wanted.tar.gz  other.tar.gz` as a statement about
# wanted.tar.gz alone: a line that says two things, believed about one of them.
printf '%s  %s  %s\n' "$cas_sha" input.tar.gz other.tar.gz > "$cas_checksum"
expect_rejection 'published checksum with a trailing field' \
	'published sha256 checksum is invalid' \
	run_inputs_function verify_published_checksum "$cas_checksum" sha256 \
	"$cas_sha" input.tar.gz
