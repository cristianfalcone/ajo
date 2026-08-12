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
subject=$repo_root/src/inputs.sh

[ -f "$subject" ] && [ ! -L "$subject" ] && [ -x "$subject" ] ||
	fail 'inputs.sh is not an executable regular file'
for required_command in \
	awk cat chmod cmp cp find grep head id ln mkdir mktemp mv \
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
	agreement_profile=$2
	agreement_lock=$3
	(
		# The reviewed surface is shell, so it is read as shell, the way
		# inputs.sh reads it: the shared Alpine base from inputs.conf and
		# the provider's roots from src/providers/<target>.conf. The subshell
		# is what keeps a deliberately mutated copy from reaching the
		# next case.
		# shellcheck source=/dev/null
		. "$agreement_conf"
		# shellcheck source=/dev/null
		. "$agreement_profile"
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
lock_agreement "$repo_root/src/inputs.conf" \
	"$repo_root/src/providers/digitalocean.conf" "$repo_root/src/inputs.lock" \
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
cp "$repo_root/src/inputs.conf" "$release_mutant"
cat >> "$release_mutant" <<'EOF'
ALPINE_RELEASE='3.25.0'
EOF

: >"$agreement_report"
set +e
lock_agreement "$release_mutant" \
	"$repo_root/src/providers/digitalocean.conf" "$repo_root/src/inputs.lock" \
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
# and the closure still predates it. The roots are provider data, so the
# mutation lands on the provider configuration.
roots_mutant=$test_root/roots-mutant.conf
cp "$repo_root/src/providers/digitalocean.conf" "$roots_mutant"
cat >> "$roots_mutant" <<'EOF'
AJO_INPUT_ROOTS="$AJO_INPUT_ROOTS
chrony"
EOF

: >"$agreement_report"
set +e
lock_agreement "$repo_root/src/inputs.conf" "$roots_mutant" \
	"$repo_root/src/inputs.lock" \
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
	"$repo_root/src/inputs.lock" > "$closure_mutant"

: >"$agreement_report"
set +e
lock_agreement "$repo_root/src/inputs.conf" \
	"$repo_root/src/providers/digitalocean.conf" "$closure_mutant" \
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
' "$repo_root/src/inputs.lock" > "$trust_mutant"

: >"$agreement_report"
set +e
lock_agreement "$repo_root/src/inputs.conf" \
	"$repo_root/src/providers/digitalocean.conf" "$trust_mutant" \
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
[ -d "$cache_target" ] && [ -z "$(find "$cache_target" -mindepth 1)" ] ||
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

# Everything above reads text. The cache is where the lock stops being a promise:
# the build consumes whatever bytes sit at the path a lock row names, so a file
# that does not match its checksum is a substituted input that every other gate
# in this repository still reports as pinned. The functions that decide it sit
# behind subcommands needing root, a network fetch and a populated cache, so they
# are lifted out of the subject the way tests/build.test.sh lifts the sealed image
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

# A lookup by name only means something after the cached inputs have been
# proven, which is the order the subject itself uses, so the two run in one
# subshell.
run_verified_lookup() {
	(
		# shellcheck source=/dev/null
		. "$inputs_library"
		# shellcheck disable=SC2034
		cache_dir=$cas_cache
		# shellcheck disable=SC2034
		work_dir=$cas_work
		verify_cached_blobs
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

# verify_cached_blobs snapshots what it verified into the work directory, and a
# snapshot left over from an earlier case would be re-verified rather than
# re-taken, so each case that runs it gets its own.
new_cas_work() {
	cas_work=$test_root/cas-work-$1
	mkdir -p "$cas_work/state"
	printf '%s\t%s\t%s\t%s\t%s\n' base minirootfs input.tar.gz \
		"$cas_sha" "$cas_size" > "$cas_work/state/blobs.tsv"
}

run_lock_validation() {
	validation_name=$1
	validation_lock=$2
	(
		# shellcheck source=/dev/null
		. "$inputs_library"
		# shellcheck source=/dev/null
		. "$repo_root/src/inputs.conf"
		# shellcheck source=/dev/null
		. "$repo_root/src/providers/digitalocean.conf"
		work_dir=$test_root/lock-validation-$validation_name
		lock_file=$validation_lock
		input_target=digitalocean
		: "$lock_file"
		mkdir -p "$work_dir/state" "$work_dir/staging"
		validate_config
		prepare_expected_roots
		validate_lock
	)
}

expect_acceptance 'locked toolchain equality' \
	run_lock_validation accepted "$repo_root/src/inputs.lock"
[ ! -s "$stdout_file" ] ||
	fail 'locked toolchain equality: unexpected stdout'
log 'locked toolchain equality passed'

toolchain_version_mutant=$test_root/toolchain-version-mutant.lock
awk -F '\t' 'BEGIN { OFS = "\t" }
	$1 == "toolchain" { $3 = "3.0.5-r0" }
	{ print }
' "$repo_root/src/inputs.lock" > "$toolchain_version_mutant"
expect_rejection 'resolved and toolchain apk-tools differ' \
	'inputs lock is invalid' \
	run_lock_validation divergent "$toolchain_version_mutant"

fake_apk_chroot() {
	fake_root=$1
	shift
	printf '%s\n' "$*" >> "$fake_apk_calls"
	[ "$1" = /sbin/apk ] || return 90
	shift
	if [ "$#" -eq 1 ] && [ "$1" = --version ]; then
		printf 'apk-tools %s, compiled for x86_64.\n' \
			"$(cat "$fake_root/apk-version")"
		return 0
	fi
	fake_operation=
	fake_output=
	while [ "$#" -gt 0 ]; do
		case $1 in
			fetch|verify) fake_operation=$1 ;;
			add)
				[ "$#" -gt 1 ] || return 91
				fake_operation=add:$2
				;;
			--output)
				[ "$#" -gt 1 ] || return 91
				fake_output=$2
				shift
				;;
		esac
		shift
	done
	case $fake_operation in
		fetch)
			[ -n "$fake_output" ] || return 91
			cp "$fake_toolchain_package" \
				"$fake_root$fake_output/$fake_toolchain_file" || return 92
			printf '%s/v%s/main/%s/%s\n' \
				"$ALPINE_MIRROR" "$ALPINE_BRANCH" \
				"$ALPINE_ARCH" "$fake_toolchain_file"
			return 0
			;;
		verify)
			case $fake_apk_calls in
				*/lock-toolchain-accepted/*) return 0 ;;
				*/lock-toolchain-unsigned/*) return 1 ;;
			esac
			return 96
			;;
		add:--initdb)
			return 0
			;;
		add:--upgrade)
			cp "$fake_upgrade_binary" "$fake_root/sbin/apk" || return 93
			chmod 0755 "$fake_root/sbin/apk" || return 94
			printf '%s\n' "$fake_upgrade_version" \
				> "$fake_root/apk-version"
			return 0
			;;
	esac
	return 95
}

repository_toolchain_work=$test_root/repository-toolchain
repository_index_source=$repository_toolchain_work/index
mkdir -p \
	"$repository_toolchain_work/staging/repositories/main" \
	"$repository_index_source"
cat > "$repository_index_source/APKINDEX" <<'EOF'
C:fixture
P:apk-tools
V:3.0.7-r0
A:x86_64

C:other
P:busybox
V:1.0-r0
A:x86_64
EOF
tar -czf \
	"$repository_toolchain_work/staging/repositories/main/APKINDEX.tar.gz" \
	-C "$repository_index_source" APKINDEX

run_repository_toolchain_version() {
	(
		# shellcheck source=/dev/null
		. "$inputs_library"
		work_dir=$repository_toolchain_work
		ALPINE_ARCH=x86_64
		read_repository_apk_version
	)
}

expect_acceptance 'verified repository toolchain version' \
	run_repository_toolchain_version
grep -Fqx '3.0.7-r0' "$stdout_file" ||
	fail 'verified repository toolchain version: selected version is wrong'
log 'verified repository toolchain version passed'

matching_toolchain_work=$test_root/matching-toolchain
matching_toolchain_root=$matching_toolchain_work/bootstrap
mkdir -p "$matching_toolchain_work/state" \
	"$matching_toolchain_root/sbin"
printf 'signed bootstrap apk\n' > "$matching_toolchain_root/sbin/apk"
chmod 0755 "$matching_toolchain_root/sbin/apk"
printf '3.0.6-r0\n' > "$matching_toolchain_root/apk-version"
matching_toolchain_sha=$(sha256sum "$matching_toolchain_root/sbin/apk")
matching_toolchain_sha=${matching_toolchain_sha%% *}
printf 'apk-tools\t3.0.6-r0\tx86_64\t%s\n' \
	"$matching_toolchain_sha" \
	> "$matching_toolchain_work/state/toolchain.tsv"
: > "$matching_toolchain_work/state/packages.tsv"
matching_apk_calls=$matching_toolchain_work/apk-calls
: > "$matching_apk_calls"

run_matching_toolchain() {
	(
		# shellcheck source=/dev/null
		. "$inputs_library"
		work_dir=$matching_toolchain_work
		ALPINE_ARCH=x86_64
		fake_apk_calls=$matching_apk_calls
		# Called through the sourced inputs library.
		# shellcheck disable=SC2329
		chroot() {
			fake_apk_chroot "$@"
		}
		reproduce_locked_toolchain "$matching_toolchain_root"
		validate_toolchain "$matching_toolchain_root"
	)
}

expect_acceptance 'matching bootstrap toolchain materializes' \
	run_matching_toolchain
[ ! -s "$stdout_file" ] ||
	fail 'matching bootstrap toolchain materializes: unexpected stdout'
if grep -Fq ' add --upgrade ' "$matching_apk_calls"; then
	fail 'matching bootstrap toolchain materializes: upgrade was not conditional'
fi
log 'matching bootstrap toolchain materializes unchanged'

upgraded_toolchain_work=$test_root/upgraded-toolchain
upgraded_toolchain_root=$upgraded_toolchain_work/bootstrap
upgraded_toolchain_binary=$upgraded_toolchain_work/upgraded-apk
upgraded_toolchain_file=apk-tools-3.0.7-r0.apk
mkdir -p \
	"$upgraded_toolchain_work/state" \
	"$upgraded_toolchain_root/sbin" \
	"$upgraded_toolchain_root/var/lib/ajo-inputs/main/x86_64"
printf 'signed bootstrap apk\n' > "$upgraded_toolchain_root/sbin/apk"
chmod 0755 "$upgraded_toolchain_root/sbin/apk"
printf '3.0.6-r0\n' > "$upgraded_toolchain_root/apk-version"
printf 'repository upgraded apk\n' > "$upgraded_toolchain_binary"
chmod 0755 "$upgraded_toolchain_binary"
upgraded_toolchain_sha=$(sha256sum "$upgraded_toolchain_binary")
upgraded_toolchain_sha=${upgraded_toolchain_sha%% *}
printf 'locked package\n' \
	> "$upgraded_toolchain_root/var/lib/ajo-inputs/main/x86_64/$upgraded_toolchain_file"
printf 'main\tapk-tools\t3.0.7-r0\tx86_64\t%s\thttps://example.invalid/%s\t%s\t15\n' \
	"$upgraded_toolchain_file" "$upgraded_toolchain_file" \
	"$upgraded_toolchain_sha" \
	> "$upgraded_toolchain_work/state/packages.tsv"
printf 'apk-tools\t3.0.7-r0\tx86_64\t%s\n' \
	"$upgraded_toolchain_sha" \
	> "$upgraded_toolchain_work/state/toolchain.tsv"
upgraded_apk_calls=$upgraded_toolchain_work/apk-calls
: > "$upgraded_apk_calls"

run_upgraded_materialization() {
	(
		# shellcheck source=/dev/null
		. "$inputs_library"
		work_dir=$upgraded_toolchain_work
		ALPINE_ARCH=x86_64
		fake_apk_calls=$upgraded_apk_calls
		fake_upgrade_binary=$upgraded_toolchain_binary
		fake_upgrade_version=3.0.7-r0
		# Called through the sourced inputs library.
		# shellcheck disable=SC2329
		chroot() {
			fake_apk_chroot "$@"
		}
		reproduce_locked_toolchain "$upgraded_toolchain_root"
		validate_toolchain "$upgraded_toolchain_root"
	)
}

expect_acceptance 'locked upgraded toolchain materializes' \
	run_upgraded_materialization
[ ! -s "$stdout_file" ] ||
	fail 'locked upgraded toolchain materializes: unexpected stdout'
cmp -s "$upgraded_toolchain_root/sbin/apk" "$upgraded_toolchain_binary" ||
	fail 'locked upgraded toolchain materializes: upgraded binary was not installed'
# apk-tools carries a split-out runtime, so the reproduction resolves the name
# against the staged mirror instead of naming one file. The mirror holds exactly
# the locked packages, so it pins the version, and the network stays masked.
grep -Fqx \
	'/sbin/apk --keys-dir /var/lib/ajo-inputs/keys --no-cache --no-logfile --no-network --repositories-file /var/lib/ajo-inputs/repositories-chroot add --upgrade apk-tools' \
	"$upgraded_apk_calls" ||
	fail 'locked upgraded toolchain materializes: install did not resolve offline from the locked mirror'
log 'locked upgraded toolchain materializes reproducibly'

printf 'apk-tools\t3.0.7-r0\tx86_64\t%s\n' \
	'0000000000000000000000000000000000000000000000000000000000000000' \
	> "$upgraded_toolchain_work/state/toolchain.tsv"
expect_rejection 'materialized toolchain digest mismatch' \
	'APK binary does not match the lock' \
	run_upgraded_materialization

prepare_lock_toolchain_fixture() {
	fixture_name=$1
	lock_toolchain_work=$test_root/lock-toolchain-$fixture_name
	lock_toolchain_root=$lock_toolchain_work/bootstrap
	lock_toolchain_binary=$lock_toolchain_work/upgraded-apk
	lock_toolchain_package=$lock_toolchain_work/apk-tools-3.0.7-r0.apk
	lock_toolchain_calls=$lock_toolchain_work/apk-calls
	mkdir -p \
		"$lock_toolchain_work/staging/release" \
		"$lock_toolchain_work/staging/keys" \
		"$lock_toolchain_work/staging/repositories/main" \
		"$lock_toolchain_work/staging/repositories/community" \
		"$lock_toolchain_root/sbin"
	printf 'signed bootstrap apk\n' > "$lock_toolchain_root/sbin/apk"
	chmod 0755 "$lock_toolchain_root/sbin/apk"
	printf '3.0.6-r0\n' > "$lock_toolchain_root/apk-version"
	printf 'repository upgraded apk\n' > "$lock_toolchain_binary"
	chmod 0755 "$lock_toolchain_binary"
	printf 'signed repository package\n' > "$lock_toolchain_package"
	for fixture_file in \
		alpine-minirootfs-3.24.1-x86_64.tar.gz.asc \
		alpine-minirootfs-3.24.1-x86_64.tar.gz.sha256 \
		alpine-minirootfs-3.24.1-x86_64.tar.gz.sha512
	do
		printf 'fixture\n' > "$lock_toolchain_work/staging/release/$fixture_file"
	done
	printf 'fixture\n' > "$lock_toolchain_work/staging/keys/ncopa.asc"
	printf 'fixture\n' \
		> "$lock_toolchain_work/staging/keys/alpine-test.rsa.pub"
	printf 'fixture\n' \
		> "$lock_toolchain_work/staging/repositories/main/APKINDEX.tar.gz"
	printf 'fixture\n' \
		> "$lock_toolchain_work/staging/repositories/community/APKINDEX.tar.gz"
	printf 'apk-tools\t3.0.7-r0\n' > "$lock_toolchain_work/roots.tsv"
	lock_toolchain_package_sha=$(sha256sum "$lock_toolchain_package")
	lock_toolchain_package_sha=${lock_toolchain_package_sha%% *}
	lock_toolchain_package_size=$(stat -c '%s' "$lock_toolchain_package")
	printf 'main\tapk-tools\t3.0.7-r0\tx86_64\tapk-tools-3.0.7-r0.apk\thttps://mirror.invalid/v3.24/main/x86_64/apk-tools-3.0.7-r0.apk\t%s\t%s\n' \
		"$lock_toolchain_package_sha" "$lock_toolchain_package_size" \
		> "$lock_toolchain_work/packages.tsv"
	: > "$lock_toolchain_work/apk-lock.log"
	: > "$lock_toolchain_calls"
}

run_lock_toolchain_upgrade() {
	fixture_name=$1
	(
		prepare_lock_toolchain_fixture "$fixture_name"
		# shellcheck source=/dev/null
		. "$inputs_library"
		work_dir=$lock_toolchain_work
		bootstrap_root=$lock_toolchain_root
		input_target=digitalocean
		ALPINE_RELEASE=3.24.1
		ALPINE_BRANCH=3.24
		ALPINE_ARCH=x86_64
		ALPINE_MIRROR=https://mirror.invalid
		ALPINE_BASE_SHA256=0000000000000000000000000000000000000000000000000000000000000000
		ALPINE_BASE_SIZE=1
		ALPINE_RELEASE_KEY_FINGERPRINT=0000000000000000000000000000000000000000
		ALPINE_RELEASE_KEY_URL=https://keys.invalid/release
		ALPINE_RELEASE_KEY_SHA256=1111111111111111111111111111111111111111111111111111111111111111
		ALPINE_APK_KEY_ID=12345678
		ALPINE_APK_KEY_FILE=alpine-test.rsa.pub
		ALPINE_APK_KEY_URL=https://keys.invalid/apk
		ALPINE_APK_KEY_SHA256=2222222222222222222222222222222222222222222222222222222222222222
		combined_cache=/var/lib/ajo-lock/cache-combined
		remote_repositories=/var/lib/ajo-lock/repositories
		: "$input_target" "$combined_cache" "$remote_repositories"
		fake_apk_calls=$lock_toolchain_calls
		fake_toolchain_package=$lock_toolchain_package
		fake_toolchain_file=apk-tools-3.0.7-r0.apk
		fake_upgrade_binary=$lock_toolchain_binary
		fake_upgrade_version=3.0.7-r0
		# These overrides isolate the signed toolchain transition from
		# repository transport while exercising its exact command contract.
		# shellcheck disable=SC2329
		read_repository_apk_version() {
			printf '3.0.7-r0\n'
		}
		# shellcheck disable=SC2329
		initialize_solver_root() {
			mkdir -p "$bootstrap_root$1"
		}
		# shellcheck disable=SC2329
		parse_package_info() {
			printf 'apk-tools\t3.0.7-r0\tx86_64\n'
		}
		# shellcheck disable=SC2329
		chroot() {
			fake_apk_chroot "$@"
		}
		upgrade_bootstrap_toolchain
		write_candidate_lock
		tab=$(printf '\t')
		lock_toolchain_sha=$(sha256sum "$lock_toolchain_binary")
		lock_toolchain_sha=${lock_toolchain_sha%% *}
		grep -Fqx \
			"toolchain${tab}apk-tools${tab}3.0.7-r0${tab}x86_64${tab}${lock_toolchain_sha}${tab}sha256" \
			"$lock_toolchain_work/inputs.lock" ||
			fail 'upgraded lock toolchain: row does not record the upgraded binary'
	)
}

expect_acceptance 'upgraded lock toolchain row' \
	run_lock_toolchain_upgrade accepted
[ ! -s "$stdout_file" ] ||
	fail 'upgraded lock toolchain row: unexpected stdout'
log 'upgraded lock toolchain row records upgraded version and digest'

expect_rejection 'unsigned apk-tools upgrade' \
	'repository apk-tools package signature is invalid' \
	run_lock_toolchain_upgrade unsigned
unsigned_toolchain_calls=$test_root/lock-toolchain-unsigned/apk-calls
if grep -Fq ' add --upgrade ' "$unsigned_toolchain_calls"; then
	fail 'unsigned apk-tools upgrade: unverified package reached installation'
fi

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
# here: if cache_blob_path ever moves a family, these fixtures move with it.
cas_object=$(run_inputs_function cache_blob_path base minirootfs input.tar.gz) ||
	fail 'cannot derive a cached input path'
cas_bucket=${cas_object%/*}
mkdir -p "$cas_bucket"
place_object "$cas_object" "$cas_source"
new_cas_work fixture

expect_acceptance 'pinned cached input' \
	run_inputs_function verify_blob "$cas_object" "$cas_sha" "$cas_size"
[ ! -s "$stdout_file" ] ||
	fail 'pinned cached input: unexpected stdout'
log 'pinned cached input accepted'

# Content addressing stated as its own failure: same name, same length, different
# bytes. This is the one an attacker gets to choose, and a digest comparison
# weakened to a size comparison would pass it without a word.
cas_substituted=$test_root/cas-substituted
printf 'SEALED ALPINE INPUT\n' > "$cas_substituted"
[ "$(stat -c '%s' "$cas_substituted")" = "$cas_size" ] ||
	fail 'substituted fixture is not the length of the sealed object'
place_object "$cas_object" "$cas_substituted"
expect_rejection 'substituted cached input' \
	'cached input digest does not match the lock: input.tar.gz' \
	run_inputs_function verify_blob "$cas_object" "$cas_sha" "$cas_size"

# A download that died halfway leaves a file whose name is still correct. Size is
# compared before the digest, so both of these must name size: a digest
# diagnostic here would mean the cheap check no longer runs.
cas_truncated=$test_root/cas-truncated
head -c $((cas_size - 1)) "$cas_source" > "$cas_truncated"
place_object "$cas_object" "$cas_truncated"
expect_rejection 'truncated cached input' \
	'cached input size does not match the lock: input.tar.gz' \
	run_inputs_function verify_blob "$cas_object" "$cas_sha" "$cas_size"

cas_empty=$test_root/cas-empty
: > "$cas_empty"
place_object "$cas_object" "$cas_empty"
expect_rejection 'empty cached input' \
	'cached input size does not match the lock: input.tar.gz' \
	run_inputs_function verify_blob "$cas_object" "$cas_sha" "$cas_size"

# The content is right and the length is right; only the type is wrong. A symlink
# is how a bucket full of correct-looking objects can still read a file that
# something else owns and can rewrite after the digest was taken, so `-f` alone
# accepts it and only the explicit `! -L` refuses.
rm -f -- "$cas_object"
ln -s "$cas_source" "$cas_object"
expect_rejection 'symbolic link in place of a cached input' \
	'required cached input is unavailable: input.tar.gz' \
	run_inputs_function verify_blob "$cas_object" "$cas_sha" "$cas_size"

# A symlink is not the only wrong thing that can occupy an object path. A
# directory answers `-e`, so a type gate relaxed that far lets one through to the
# size comparison and the run dies reporting a size mismatch for something that
# was never an object at all. The status is the same and the reason is not, and
# the reason is the only part that says what is really in the cache.
rm -f -- "$cas_object"
mkdir "$cas_object"
expect_rejection 'directory in place of a cached input' \
	'required cached input is unavailable: input.tar.gz' \
	run_inputs_function verify_blob "$cas_object" "$cas_sha" "$cas_size"
rmdir "$cas_object"
place_object "$cas_object" "$cas_source"

# The filename is the only thing that decides where a read lands, so a lock row
# whose filename walks out of its family must not be turned into a path at all.
expect_rejection 'cached input name that traverses' \
	'cached input filename is invalid' \
	run_inputs_function cache_blob_path base minirootfs ../../../etc/passwd

# Everything downstream reads the snapshot, not the cache. If the snapshot were
# not a byte copy of what was verified, verification would be a statement about
# one file and the build a statement about another.
new_cas_work accept
expect_acceptance 'verified input snapshot' \
	run_inputs_function verify_cached_blobs
cas_snapshot=$cas_work/verified/$cas_sha
[ -f "$cas_snapshot" ] && [ ! -L "$cas_snapshot" ] ||
	fail 'verified input snapshot was not taken'
cmp -s "$cas_snapshot" "$cas_source" ||
	fail 'verified input snapshot is not the file that was verified'
[ "$(stat -c '%a' "$cas_snapshot")" = 400 ] ||
	fail 'verified input snapshot is writable'
log 'verified input snapshot passed'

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

# Two rows claiming to be the same artifact with different digests. Both files
# verify, because each matches its own row, so nothing earlier can tell that the
# lock disagrees with itself; a resolver that took the first match would hand the
# build whichever row happened to be written first.
cas_rival=$test_root/cas-rival
printf 'rival alpine input\n' > "$cas_rival"
cas_rival_sha=$(sha256sum "$cas_rival")
cas_rival_sha=${cas_rival_sha%% *}
cas_rival_size=$(stat -c '%s' "$cas_rival")
cas_rival_object=$(
	run_inputs_function cache_blob_path base minirootfs rival.tar.gz
) || fail 'cannot derive the rival cached input path'
mkdir -p "${cas_rival_object%/*}"
cp "$cas_rival" "$cas_rival_object"
chmod 0444 "$cas_rival_object"
new_cas_work ambiguous
printf '%s\t%s\t%s\t%s\t%s\n' base minirootfs rival.tar.gz \
	"$cas_rival_sha" "$cas_rival_size" >> "$cas_work/state/blobs.tsv"
expect_rejection 'ambiguous locked blob' \
	'inputs lock has an unresolved blob' \
	run_verified_lookup base minirootfs

# Storing is how the lock command fills the cache. What it must guarantee is
# smaller than the old create-only seal and stated exactly: the installed file
# matches the lock, a file that already matches is left untouched, and one that
# does not is replaced -- the cache mirrors the current lock and holds no
# authority of its own.
cas_cache=$test_root/cas-store-cache
mkdir "$cas_cache"
expect_acceptance 'stored input' \
	run_inputs_function store_blob "$cas_source" \
	base minirootfs input.tar.gz "$cas_sha" "$cas_size"
cas_stored=$(
	run_inputs_function cache_blob_path base minirootfs input.tar.gz
) || fail 'cannot derive the stored input path'
[ "$(stat -c '%a' "$cas_stored")" = 444 ] ||
	fail 'stored input: the stored file is writable'
cas_stored_identity=$(stat -c '%d:%i' "$cas_stored") ||
	fail 'cannot identify the stored input'
expect_acceptance 'idempotent store' \
	run_inputs_function store_blob "$cas_source" \
	base minirootfs input.tar.gz "$cas_sha" "$cas_size"
[ "$(stat -c '%d:%i' "$cas_stored")" = "$cas_stored_identity" ] ||
	fail 'idempotent store: a matching file was rewritten'
log 'stored input passed'

# Storing and verifying are two halves of one lifecycle and the lock command
# runs them in this order, but nothing above ever ran the second over a cache
# the first produced.
new_cas_work stored
expect_acceptance 'stored cache verifies' \
	run_inputs_function verify_cached_blobs
log 'stored cache verifies passed'

# A stale file at the published name -- a previous lock's index, a tampered
# package -- is replaced by the store, and what lands must be what the lock
# names. The old cache treated this as a refusal; the mirror model treats the
# lock as the only authority and the cache as its projection.
place_object "$cas_stored" "$cas_substituted"
expect_acceptance 'store over a stale input' \
	run_inputs_function store_blob "$cas_source" \
	base minirootfs input.tar.gz "$cas_sha" "$cas_size"
cmp -s "$cas_stored" "$cas_source" ||
	fail 'store over a stale input: the stale bytes survived'
[ -z "$(find "$cas_cache" -name '.ajo-blob.*' -print)" ] ||
	fail 'store over a stale input: a staged temporary was left behind'

# The write path needs its own guard, because storing through a symlinked
# family directory would put the file wherever the link points and the cache
# the caller validated would never see it.
cas_elsewhere=$test_root/cas-elsewhere
mkdir "$cas_elsewhere"
rm -rf -- "$cas_cache/release"
ln -s "$cas_elsewhere" "$cas_cache/release"
expect_rejection 'store through a symbolic link' \
	'input cache directory is unsafe' \
	run_inputs_function store_blob "$cas_source" \
	base minirootfs input.tar.gz "$cas_sha" "$cas_size"
[ -z "$(find "$cas_elsewhere" -mindepth 1 -print)" ] ||
	fail 'store through a symbolic link: a file escaped the cache'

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
