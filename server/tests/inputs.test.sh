#!/bin/sh
# shellcheck source=lib.sh
. "$(dirname -- "$0")/lib.sh"
subject=$root/src/inputs.sh

[ -f "$subject" ] && [ ! -L "$subject" ] && [ -x "$subject" ] ||
	fail 'inputs.sh is not an executable regular file'
for required_command in awk cat chmod cmp cp grep head ln ls mkdir mkfifo mv \
	rm sha256sum stat timeout
do
	command -v "$required_command" >/dev/null 2>&1 ||
		fail "required command not found: $required_command"
done

stdout_file=$work/stdout
stderr_file=$work/stderr

# The exact line, not a nonzero status: a rejection for the wrong reason
# rejects nothing.
expect_rejection() {
	rejection_name=$1
	rejection_reason=$2
	shift 2
	set +e
	"$@" >"$stdout_file" 2>"$stderr_file"
	rejection_status=$?
	set -e
	[ "$rejection_status" -eq 1 ] ||
		fail "$rejection_name: expected status 1, got $rejection_status"
	[ ! -s "$stdout_file" ] || fail "$rejection_name: unexpected stdout"
	grep -Fqx "[ajo] [error] $rejection_reason" "$stderr_file" ||
		fail "$rejection_name: missing exact diagnostic: $rejection_reason"
	log "$rejection_name passed"
}

expect_acceptance() {
	acceptance_name=$1
	shift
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
	log "$acceptance_name passed"
}

# Run one function of the production modules in a subshell.
inputs_function() (
	# shellcheck source=/dev/null
	. "$root/src/lib.sh"
	# shellcheck source=/dev/null
	. "$root/src/inputs/root.sh"
	# shellcheck source=/dev/null
	. "$root/src/inputs/lock.sh"
	"$@"
)

# The lock must pin what inputs.conf and the profile name: the release's
# minirootfs, the reviewed APK key and exactly one package per root.
lock_agreement() {
	# shellcheck source=/dev/null
	. "$1"
	# shellcheck source=/dev/null
	. "$2"
	# Consumed by the sourced module, which sets root_constraints.
	# shellcheck disable=SC2034
	lock_file=$3
	# shellcheck disable=SC2034
	base_file=alpine-minirootfs-$ALPINE_RELEASE-$ALPINE_ARCH.tar.gz
	check_lock
	# shellcheck disable=SC2154
	printf '%s\n' "$root_constraints"
}
conf=$root/src/inputs.conf
profile=$root/src/providers/digitalocean.conf
lock=$root/src/inputs.lock

expect_acceptance 'lock agreement' \
	inputs_function lock_agreement "$conf" "$profile" "$lock"
doas_file=$(awk -F '\t' '$1 ~ /\/doas-[0-9][^-]*-r[0-9]+[.]apk$/ { print $1 }' \
	"$lock")
doas_version=${doas_file##*/doas-}
grep -Fq " doas=${doas_version%.apk}" "$stdout_file" ||
	fail 'lock agreement: the doas root is not pinned to its locked version'

release_mutant=$work/release-mutant.conf
cp "$conf" "$release_mutant"
printf "ALPINE_RELEASE='3.25.0'\n" >> "$release_mutant"
expect_rejection 'stale release' \
	'inputs lock does not pin alpine-minirootfs-3.25.0-x86_64.tar.gz' \
	inputs_function lock_agreement "$release_mutant" "$profile" "$lock"

key_mutant=$work/key-mutant.conf
cp "$conf" "$key_mutant"
printf "ALPINE_APK_KEY_SHA256='%064d'\n" 0 >> "$key_mutant"
expect_rejection 'unreviewed APK key' \
	'inputs lock does not pin the reviewed APK key' \
	inputs_function lock_agreement "$key_mutant" "$profile" "$lock"

release_key_mutant=$work/release-key-mutant.conf
cp "$conf" "$release_key_mutant"
printf "ALPINE_RELEASE_KEY_SHA256='%064d'\n" 0 >> "$release_key_mutant"
expect_rejection 'unreviewed release key row' \
	'inputs lock does not pin the reviewed release key' \
	inputs_function lock_agreement "$release_key_mutant" "$profile" "$lock"

release_row_mutant=$work/release-row-mutant.lock
awk -F '\t' '$1 != "ncopa.asc"' "$lock" > "$release_row_mutant"
expect_rejection 'missing release key row' \
	'inputs lock does not pin the reviewed release key' \
	inputs_function lock_agreement "$conf" "$profile" "$release_row_mutant"

roots_mutant=$work/roots-mutant.conf
cp "$profile" "$roots_mutant"
cat >> "$roots_mutant" <<'EOF'
AJO_INPUT_ROOTS="$AJO_INPUT_ROOTS
chrony"
EOF
expect_rejection 'unlocked root' \
	'inputs lock does not pin one chrony package' \
	inputs_function lock_agreement "$conf" "$roots_mutant" "$lock"

closure_mutant=$work/closure-mutant.lock
awk -F '\t' -v name="$doas_file" '$1 != name' "$lock" > "$closure_mutant"
expect_rejection 'incomplete closure' \
	'inputs lock does not pin one doas package' \
	inputs_function lock_agreement "$conf" "$profile" "$closure_mutant"

versions_mutant=$work/versions-mutant.lock
awk -F '\t' -v name="$doas_file" 'BEGIN { OFS = "\t" }
	{ print }
	$1 == name { $1 = "main/x86_64/doas-0.1-r0.apk"; print }
' "$lock" > "$versions_mutant"
expect_rejection 'two versions of a root' \
	'inputs lock does not pin one doas package' \
	inputs_function lock_agreement "$conf" "$profile" "$versions_mutant"

# apk trusts every file in the keys directory, so the lock's only key row is
# the reviewed one, and a name appears once so no later row replaces it.
apk_key_name=$(awk -F '\t' '$1 ~ /^keys\// { print $1 }' "$lock")
other_sha=$(printf '%064d' 1)
duplicate_key_mutant=$work/duplicate-key-mutant.lock
{
	cat "$lock"
	printf '%s\t%s\t1\thttps://mirror.invalid/key\n' "$apk_key_name" "$other_sha"
} > "$duplicate_key_mutant"
expect_rejection 'second row for the APK key' \
	"inputs lock names an input twice: $apk_key_name" \
	inputs_function lock_agreement "$conf" "$profile" "$duplicate_key_mutant"

extra_key_mutant=$work/extra-key-mutant.lock
{
	cat "$lock"
	printf 'keys/other.rsa.pub\t%s\t1\thttps://mirror.invalid/key\n' "$other_sha"
} > "$extra_key_mutant"
expect_rejection 'unreviewed extra APK key' \
	'inputs lock does not pin the reviewed APK key' \
	inputs_function lock_agreement "$conf" "$profile" "$extra_key_mutant"

for malformed_row in \
	"main/x86_64/extra.apk	$(printf '%064d' 0 | tr 0 A)	1	https://mirror.invalid/x" \
	"main/x86_64/extra.apk	../$(printf '%061d' 0)	1	https://mirror.invalid/x" \
	"main/x86_64/extra.apk	$other_sha	1k	https://mirror.invalid/x" \
	"main/x86_64/extra.apk	$other_sha	1" \
	"main/x86_64/extra.apk	$other_sha	1	https://mirror.invalid/x	x"
do
	malformed_mutant=$work/malformed-mutant.lock
	{
		printf '%s\n' "$malformed_row"
		cat "$lock"
	} > "$malformed_mutant"
	expect_rejection 'malformed lock row' \
		'inputs lock has a malformed row: 1' \
		inputs_function lock_agreement "$conf" "$profile" "$malformed_mutant"
done
for unsafe_name in /etc/escaped main//escaped main/./escaped main/../escaped \
	main/x86_64/..
do
	unsafe_mutant=$work/unsafe-mutant.lock
	{
		printf '%s\t%s\t1\thttps://mirror.invalid/x\n' "$unsafe_name" "$other_sha"
		cat "$lock"
	} > "$unsafe_mutant"
	expect_rejection "unsafe lock name $unsafe_name" \
		"inputs lock names an unsafe path: $unsafe_name" \
		inputs_function lock_agreement "$conf" "$profile" "$unsafe_mutant"
done

# Every locked input is copied out of the cache and checked before anything
# reads it. Size is compared before the digest, so a short file names size.
stage_cache=$work/stage-cache
mkdir "$stage_cache"
stage_source=$work/stage-source
printf 'sealed alpine input\n' > "$stage_source"
stage_sha=$(sha256sum "$stage_source")
stage_sha=${stage_sha%% *}
stage_size=$(stat -c '%s' "$stage_source")
stage_name=main/x86_64/input-1.0-r0.apk
stage_lock=$work/stage.lock
printf '%s\t%s\t%s\thttps://mirror.invalid/v3.24/%s\n' \
	"$stage_name" "$stage_sha" "$stage_size" "$stage_name" > "$stage_lock"

run_stage() {
	# Consumed by the sourced module.
	# shellcheck disable=SC2034
	work_dir=$work/stage
	rm -rf -- "$work_dir"
	mkdir "$work_dir"
	# shellcheck disable=SC2034
	lock_file=$stage_lock
	# shellcheck disable=SC2034
	cache_dir=$stage_cache
	stage_inputs
}

place_object() {
	rm -rf -- "${stage_cache:?}/$stage_sha"
	cp "$1" "$stage_cache/$stage_sha"
}

place_object "$stage_source"
expect_acceptance 'staged input' inputs_function run_stage
cmp -s "$work/stage/inputs/$stage_name" "$stage_source" ||
	fail 'staged input: the staged copy is not the verified bytes'

stage_substituted=$work/stage-substituted
printf 'SEALED ALPINE INPUT\n' > "$stage_substituted"
place_object "$stage_substituted"
expect_rejection 'substituted cached input' \
	"cached input digest does not match the lock: $stage_name" \
	inputs_function run_stage

stage_truncated=$work/stage-truncated
head -c $((stage_size - 1)) "$stage_source" > "$stage_truncated"
place_object "$stage_truncated"
expect_rejection 'truncated cached input' \
	"cached input size does not match the lock: $stage_name" \
	inputs_function run_stage

rm -f -- "${stage_cache:?}/$stage_sha"
expect_rejection 'missing cached input' \
	"cached input is unavailable: $stage_name" \
	inputs_function run_stage

mkdir "$stage_cache/$stage_sha"
expect_rejection 'directory in place of a cached input' \
	"cached input is unavailable: $stage_name" \
	inputs_function run_stage

rm -rf -- "${stage_cache:?}/$stage_sha"
ln -s "$stage_source" "$stage_cache/$stage_sha"
expect_rejection 'symbolic link in place of a cached input' \
	"cached input is unavailable: $stage_name" \
	inputs_function run_stage

# Copying a FIFO blocks until something writes to it, so a bounded run.
rm -f -- "${stage_cache:?}/$stage_sha"
mkfifo "$stage_cache/$stage_sha"
# Release a copy a regression left blocked on the FIFO.
# shellcheck disable=SC2016,SC2329
teardown() {
	[ ! -p "$stage_cache/$stage_sha" ] ||
		timeout 1 sh -c ': > "$1"' sh "$stage_cache/$stage_sha" || :
}
# The single-quoted script expands in the child shell.
# shellcheck disable=SC2016
expect_rejection 'FIFO in place of a cached input' \
	"cached input is unavailable: $stage_name" \
	timeout 10 sh -c '
		. "$1/src/lib.sh"
		. "$1/src/inputs/root.sh"
		work_dir=$2 lock_file=$3 cache_dir=$4
		rm -rf -- "$work_dir"
		mkdir "$work_dir"
		stage_inputs
	' sh "$root" "$work/stage" "$stage_lock" "$stage_cache"

# Materialization checks the lock before it stages anything, so a name that
# leaves the staged mirror writes nothing.
place_object "$stage_source"
traversal_lock=$work/traversal.lock
{
	printf '../../escaped-input\t%s\t%s\thttps://mirror.invalid/x\n' \
		"$stage_sha" "$stage_size"
	cat "$lock"
} > "$traversal_lock"
run_traversal() {
	# shellcheck source=/dev/null
	. "$conf"
	# shellcheck source=/dev/null
	. "$profile"
	# shellcheck disable=SC2034
	base_file=alpine-minirootfs-$ALPINE_RELEASE-$ALPINE_ARCH.tar.gz
	# shellcheck disable=SC2034
	work_dir=$work/stage
	rm -rf -- "$work_dir"
	mkdir "$work_dir"
	# shellcheck disable=SC2034
	lock_file=$traversal_lock
	# shellcheck disable=SC2034
	cache_dir=$stage_cache
	# shellcheck disable=SC2329
	verify_release_signature() { die 'reached the release signature'; }
	materialize_locked_root
}
expect_rejection 'lock name that leaves the mirror' \
	'inputs lock names an unsafe path: ../../escaped-input' \
	inputs_function run_traversal
[ ! -e "$work/escaped-input" ] ||
	fail 'lock name that leaves the mirror: root wrote outside the work directory'

# The lock generator downloads over HTTPS only, without redirects or proxies.
download_work=$work/download
mkdir "$download_work"
run_download() {
	# Consumed by the sourced module.
	# shellcheck disable=SC2034
	work_dir=$download_work
	# shellcheck disable=SC2034
	staged=$download_work/inputs
	# shellcheck disable=SC2329
	wget() {
		printf '%s\n' "$@" > "$download_work/wget-arguments"
		for wget_argument; do
			case $wget_argument in
				--output-document=*)
					printf 'fixture\n' > "${wget_argument#--output-document=}"
					;;
			esac
		done
	}
	download "$@"
}

expect_acceptance 'HTTPS download' \
	inputs_function run_download keys/input.pub https://mirror.invalid/input.pub
for wget_option in --https-only --max-redirect=0 --no-proxy; do
	grep -Fqx -- "$wget_option" "$download_work/wget-arguments" ||
		fail "HTTPS download: wget ran without $wget_option"
done
[ -f "$download_work/inputs/keys/input.pub" ] ||
	fail 'HTTPS download: the input was not staged under its name'
grep -Fqx "keys/input.pub	https://mirror.invalid/input.pub" \
	"$download_work/sources" ||
	fail 'HTTPS download: the input row was not recorded'
rm -f -- "$download_work/wget-arguments"
expect_rejection 'plain HTTP download' \
	'refusing a non-HTTPS input URL: http://mirror.invalid/input.pub' \
	inputs_function run_download input.pub http://mirror.invalid/input.pub
[ ! -e "$download_work/wget-arguments" ] ||
	fail 'plain HTTP download: wget ran'

run_plain_mirror() {
	# shellcheck disable=SC2034
	ALPINE_MIRROR=http://mirror.invalid/alpine
	# shellcheck disable=SC2329
	wget() { return 1; }
	lock_inputs
}
expect_rejection 'plain HTTP mirror' 'Alpine mirror must use HTTPS' \
	inputs_function run_plain_mirror

# The resolver's package URLs become staged paths and lock rows: each is one
# plain file name in a locked repository.
closure_work=$work/closure
run_closure() {
	# shellcheck source=/dev/null
	. "$conf"
	# shellcheck source=/dev/null
	. "$profile"
	closure_url=$1
	rm -rf -- "$closure_work"
	# shellcheck disable=SC2034
	work_dir=$closure_work/work
	# shellcheck disable=SC2034
	branch_url=https://mirror.invalid/alpine/v3.24
	# shellcheck disable=SC2034
	staged=$work_dir/inputs
	# shellcheck disable=SC2034
	bootstrap=$work_dir/bootstrap
	mkdir -p "$bootstrap/var/lib/ajo-lock/packages"
	printf 'package\n' \
		> "$bootstrap/var/lib/ajo-lock/packages/${closure_url##*/}"
	# shellcheck disable=SC2329
	resolver_apk() {
		case " $* " in
			*' fetch '*) printf '%s\n' "$closure_url" ;;
		esac
	}
	lock_packages
}
closure_branch=https://mirror.invalid/alpine/v3.24
expect_acceptance 'resolved package URL' \
	inputs_function run_closure "$closure_branch/main/x86_64/musl-1.2.5-r0.apk"
[ -f "$closure_work/work/inputs/main/x86_64/musl-1.2.5-r0.apk" ] ||
	fail 'resolved package URL: the package was not staged under its name'
closure_escape=$closure_branch/main/x86_64/../../../../escaped.apk
expect_rejection 'resolved package URL that leaves the mirror' \
	"APK resolver returned an unexpected URL: $closure_escape" \
	inputs_function run_closure "$closure_escape"
[ ! -e "$closure_work/escaped.apk" ] ||
	fail 'resolved package URL that leaves the mirror: root wrote outside it'
closure_tab=$(printf '%s/main/x86_64/musl\t1.2.5-r0.apk' "$closure_branch")
expect_rejection 'resolved package name with a tab' \
	"APK resolver returned an unexpected URL: $closure_tab" \
	inputs_function run_closure "$closure_tab"

# The minirootfs signature counts only when the pinned release key made it.
signature_work=$work/signature
run_signature() {
	# shellcheck source=/dev/null
	. "$conf"
	# shellcheck disable=SC2034
	base_file=minirootfs.tar.gz
	# shellcheck disable=SC2034
	work_dir=$signature_work
	rm -rf -- "$work_dir"
	mkdir "$work_dir"
	signature_signer=$1
	# shellcheck disable=SC2329
	gpg() {
		case " $* " in
			*' --verify '*)
				printf '[GNUPG:] VALIDSIG %s 2026-01-01 0 4 0 1 10 00 %s\n' \
					"$signature_signer" "$signature_signer"
				;;
		esac
	}
	verify_release_signature "$work_dir"
}
release_fingerprint=$(
	# shellcheck source=/dev/null
	. "$conf"
	printf '%s\n' "$ALPINE_RELEASE_KEY_FINGERPRINT"
)
expect_acceptance 'release key signature' \
	inputs_function run_signature "$release_fingerprint"
expect_rejection 'signature by another key' \
	'Alpine minirootfs signature has an unexpected signer' \
	inputs_function run_signature "$(printf '%040d' 0)"

# The minirootfs is listed before it is extracted: no member may leave the
# bootstrap, and the apk that root runs from the host is a regular file.
extract_work=$work/extract
extract_apk=$work/extract-apk
printf '#!/bin/sh\n' > "$extract_apk"
chmod 0755 "$extract_apk"
run_extract() {
	# shellcheck disable=SC2034
	work_dir=$extract_work
	rm -rf -- "$work_dir"
	mkdir "$work_dir"
	extract_member=$1
	extract_link=$2
	# shellcheck disable=SC2329
	tar() {
		case $1 in
			-tzf) printf '%s\n' "$extract_member" ;;
			-xzf)
				mkdir -p "$work_dir/bootstrap/sbin"
				if [ "$extract_link" = link ]; then
					ln -s "$extract_apk" "$work_dir/bootstrap/sbin/apk"
				else
					cp "$extract_apk" "$work_dir/bootstrap/sbin/apk"
				fi
				;;
		esac
	}
	extract_base "$work_dir/minirootfs.tar.gz"
}
expect_acceptance 'minirootfs extraction' \
	inputs_function run_extract sbin/apk file
for extract_member in ../escaped sbin/../../escaped /escaped; do
	expect_rejection "minirootfs member $extract_member" \
		'Alpine minirootfs contains an unsafe path' \
		inputs_function run_extract "$extract_member" file
	[ ! -e "$extract_work/bootstrap" ] ||
		fail "minirootfs member $extract_member: the minirootfs was extracted"
done
expect_rejection 'linked minirootfs apk' \
	'signed minirootfs does not contain apk' \
	inputs_function run_extract sbin/apk link

# lock accepts the downloaded release and APK keys only by their pinned SHA-256.
pins_work=$work/pins
run_key_pins() {
	# shellcheck source=/dev/null
	. "$conf"
	# shellcheck disable=SC2034
	ALPINE_BRANCH=${ALPINE_RELEASE%.*}
	# shellcheck disable=SC2034
	base_file=minirootfs.tar.gz
	# shellcheck disable=SC2034
	work_dir=$pins_work
	rm -rf -- "$work_dir"
	mkdir "$work_dir"
	fixture_sha=$(printf 'fixture\n' | sha256sum)
	fixture_sha=${fixture_sha%% *}
	# The pins are read by the sourced lock_inputs.
	# shellcheck disable=SC2034
	case $1 in
		release) ALPINE_APK_KEY_SHA256=$fixture_sha ;;
		apk) ALPINE_RELEASE_KEY_SHA256=$fixture_sha ;;
		both)
			ALPINE_RELEASE_KEY_SHA256=$fixture_sha
			ALPINE_APK_KEY_SHA256=$fixture_sha
			;;
	esac
	# shellcheck disable=SC2329
	wget() { return 1; }
	# shellcheck disable=SC2329
	download() {
		fixture_file=$work_dir/inputs/$1
		mkdir -p "${fixture_file%/*}"
		printf 'fixture\n' > "$fixture_file"
	}
	# shellcheck disable=SC2329
	verify_release_signature() { die 'reached the release signature'; }
	lock_inputs
}
expect_rejection 'unreviewed downloaded release key' \
	'downloaded Alpine release key is not the reviewed key' \
	inputs_function run_key_pins release
expect_rejection 'unreviewed downloaded APK key' \
	'downloaded Alpine APK key is not the reviewed key' \
	inputs_function run_key_pins apk
expect_rejection 'reviewed downloaded keys' 'reached the release signature' \
	inputs_function run_key_pins both

# lock publishes each input under its SHA-256 in a cache that persists between
# runs: over a stale file or link, but never into a directory or the one a
# link names, and the lock is replaced only after every object.
lock_work=$work/lock
lock_cache=$work/lock-cache
lock_outside=$work/lock-outside
lock_published=$work/lock-published
lock_fixture=$(printf 'fixture\n' | sha256sum)
lock_fixture=${lock_fixture%% *}
lock_object=$lock_cache/$lock_fixture
lock_first=$(
	# shellcheck source=/dev/null
	. "$conf"
	printf 'keys/%s\n' "$ALPINE_APK_KEY_FILE"
)
run_lock() {
	# shellcheck source=/dev/null
	. "$conf"
	# The fixtures stand in for the reviewed keys; lock_inputs reads these.
	# shellcheck disable=SC2034
	ALPINE_BRANCH=${ALPINE_RELEASE%.*}
	# shellcheck disable=SC2034
	ALPINE_RELEASE_KEY_SHA256=$lock_fixture
	# shellcheck disable=SC2034
	ALPINE_APK_KEY_SHA256=$lock_fixture
	# shellcheck disable=SC2034
	base_file=minirootfs.tar.gz
	# shellcheck disable=SC2034
	cache_dir=$lock_cache
	# shellcheck disable=SC2034
	lock_file=$lock_published
	work_dir=$lock_work
	rm -rf -- "$work_dir"
	mkdir "$work_dir"
	# shellcheck disable=SC2329
	wget() { return 1; }
	# shellcheck disable=SC2329
	download() {
		fixture_file=$work_dir/inputs/$1
		mkdir -p "${fixture_file%/*}"
		printf 'fixture\n' > "$fixture_file"
		printf '%s\t%s\n' "$1" "$2" >> "$work_dir/sources"
	}
	# shellcheck disable=SC2329
	verify_release_signature() { :; }
	# shellcheck disable=SC2329
	extract_base() {
		bootstrap=$work_dir/bootstrap
		mkdir -p "$bootstrap/etc"
	}
	# shellcheck disable=SC2329
	lock_index() { :; }
	# shellcheck disable=SC2329
	lock_packages() { :; }
	# shellcheck disable=SC2329
	resolver_apk() { :; }
	lock_inputs
}
reset_lock() {
	rm -rf -- "$lock_cache" "$lock_outside"
	mkdir "$lock_cache" "$lock_outside"
	printf 'previous lock\n' > "$lock_published"
}

reset_lock
expect_acceptance 'cached lock inputs' inputs_function run_lock
[ -f "$lock_object" ] && [ ! -L "$lock_object" ] &&
	[ "$(cat "$lock_object")" = fixture ] ||
	fail 'cached lock inputs: the object is not the locked bytes'
[ "$(awk -F '\t' -v sha="$lock_fixture" '$2 == sha { count++ }
	END { print count + 0 }' "$lock_published")" = 4 ] ||
	fail 'cached lock inputs: inputs.lock was not published'

reset_lock
printf 'builder file\n' > "$lock_outside/builder-file"
ln -s "$lock_outside/builder-file" "$lock_object"
expect_acceptance 'stale link in place of a cache object' \
	inputs_function run_lock
[ -f "$lock_object" ] && [ ! -L "$lock_object" ] &&
	[ "$(cat "$lock_outside/builder-file")" = 'builder file' ] ||
	fail 'stale link in place of a cache object: lock wrote through it'

for lock_case in directory link; do
	reset_lock
	case $lock_case in
		directory) mkdir "$lock_object" ;;
		link) ln -s "$lock_outside" "$lock_object" ;;
	esac
	expect_rejection "$lock_case in place of a cache object" \
		"cached input path is unsafe: $lock_first" \
		inputs_function run_lock
	[ -z "$(ls -A "$lock_object/")" ] ||
		fail "$lock_case in place of a cache object: lock wrote into it"
	[ "$(cat "$lock_published")" = 'previous lock' ] ||
		fail "$lock_case in place of a cache object: inputs.lock was replaced"
done

# The materialized root holds exactly the locked packages.
inventory_work=$work/inventory
inventory_root=$inventory_work/root
inventory_lock=$inventory_work/inputs.lock
inventory_keys=$inventory_root/etc/apk/keys
mkdir -p "$inventory_keys" "$inventory_root/boot" "$inventory_root/lib/apk/db"
pinned_key_name=$(
	# shellcheck source=/dev/null
	. "$conf"
	printf '%s\n' "$ALPINE_APK_KEY_FILE"
)
pinned_key=$work/pinned-key.pub
printf 'pinned apk key\n' > "$pinned_key"
pinned_key_sha=$(sha256sum "$pinned_key")
pinned_key_sha=${pinned_key_sha%% *}
cp "$pinned_key" "$inventory_keys/$pinned_key_name"
printf 'nginx:x:101:101:nginx:/var/lib/nginx:/sbin/nologin\n' \
	> "$inventory_root/etc/passwd"
: > "$inventory_root/boot/initramfs-virt"
for inventory_package in main/x86_64/musl-1.2.5-r0.apk \
	community/x86_64/doas-6.8.2-r9.apk
do
	printf '%s\t%s\t1\thttps://mirror.invalid/%s\n' "$inventory_package" \
		"$other_sha" "$inventory_package"
done > "$inventory_lock"
write_installed() {
	for installed_record; do
		printf 'P:%s\nV:%s\nA:x86_64\n\n' "${installed_record% *}" \
			"${installed_record#* }"
	done > "$inventory_root/lib/apk/db/installed"
}
run_inventory() {
	# shellcheck source=/dev/null
	. "$conf"
	printf '%s\n' "$ALPINE_RELEASE" > "$inventory_root/etc/alpine-release"
	# The fixture key stands in for the reviewed one.
	# shellcheck disable=SC2034
	ALPINE_APK_KEY_SHA256=$pinned_key_sha
	# shellcheck disable=SC2034
	target=$inventory_root
	# shellcheck disable=SC2034
	work_dir=$inventory_work
	# shellcheck disable=SC2034
	lock_file=$inventory_lock
	check_materialized_root
}
write_installed 'musl 1.2.5-r0' 'doas 6.8.2-r9'
expect_acceptance 'locked inventory' inputs_function run_inventory
write_installed 'musl 1.2.5-r0' 'doas 6.8.2-r9' 'curl 8.0.0-r0'
expect_rejection 'unlocked installed package' \
	'installed APK inventory does not match the lock' \
	inputs_function run_inventory
write_installed 'musl 1.2.5-r0'
expect_rejection 'missing locked package' \
	'installed APK inventory does not match the lock' \
	inputs_function run_inventory
write_installed 'musl 1.2.5-r0' 'doas 6.8.2-r8'
expect_rejection 'installed package of another version' \
	'installed APK inventory does not match the lock' \
	inputs_function run_inventory
write_installed 'musl 1.2.5-r0' 'doas 6.8.2-r9'

# The image trusts for updates exactly the pinned APK key: nothing else in the
# keys directory, and the pinned name holds the pinned bytes as a regular file.
for trust_case in extra hidden substituted linked missing; do
	rm -rf -- "$inventory_keys"
	mkdir "$inventory_keys"
	cp "$pinned_key" "$inventory_keys/$pinned_key_name"
	case $trust_case in
		extra) cp "$pinned_key" "$inventory_keys/other.rsa.pub" ;;
		hidden) cp "$pinned_key" "$inventory_keys/.other.rsa.pub" ;;
		substituted)
			printf 'other apk key\n' > "$inventory_keys/$pinned_key_name"
			;;
		linked)
			rm -- "$inventory_keys/$pinned_key_name"
			ln -s "$pinned_key" "$inventory_keys/$pinned_key_name"
			;;
		missing) rm -- "$inventory_keys/$pinned_key_name" ;;
	esac
	expect_rejection "$trust_case APK trust set" \
		'materialized APK trust set is not the pinned key' \
		inputs_function run_inventory
done

# Root narrows the installed keys from the host after package scripts ran, so
# it removes nothing through a linked keys directory or entry.
trust_work=$work/trust
trust_keys=$trust_work/root/etc/apk/keys
trust_victim=$trust_work/victim
run_narrow() {
	# shellcheck source=/dev/null
	. "$conf"
	# shellcheck disable=SC2034
	target=$trust_work/root
	narrow_apk_trust
}
reset_trust() {
	rm -rf -- "$trust_work"
	mkdir -p "$trust_keys" "$trust_victim"
	printf 'builder file\n' > "$trust_victim/builder-file"
	cp "$pinned_key" "$trust_keys/$pinned_key_name"
}

reset_trust
cp "$pinned_key" "$trust_keys/other.rsa.pub"
cp "$pinned_key" "$trust_keys/.other.rsa.pub"
expect_acceptance 'narrowed APK trust set' inputs_function run_narrow
[ "$(ls -A "$trust_keys")" = "$pinned_key_name" ] ||
	fail 'narrowed APK trust set: a key other than the pinned one remains'

reset_trust
rm -rf -- "$trust_keys"
ln -s "$trust_victim" "$trust_keys"
expect_rejection 'linked APK keys directory' \
	'materialized APK trust directory is invalid' \
	inputs_function run_narrow
[ -f "$trust_victim/builder-file" ] ||
	fail 'linked APK keys directory: root removed a file outside the root'

reset_trust
ln -s "$trust_victim/builder-file" "$trust_keys/other.rsa.pub"
expect_rejection 'linked APK trust entry' \
	'materialized APK trust entry is invalid' \
	inputs_function run_narrow

# Materialization reproduces the locked apk-tools offline, and only when the
# signed minirootfs carries another version.
toolchain_work=$work/toolchain
toolchain_root=$toolchain_work/bootstrap
toolchain_binary=$toolchain_work/upgraded-apk
toolchain_lock=$toolchain_work/inputs.lock
toolchain_calls=$toolchain_work/apk-calls
mkdir -p "$toolchain_root/sbin"
printf 'repository upgraded apk\n' > "$toolchain_binary"
printf 'main/x86_64/apk-tools-3.0.7-r0.apk\t%064d\t1\thttps://mirror.invalid/apk-tools-3.0.7-r0.apk\n' \
	0 > "$toolchain_lock"

fake_chroot() {
	fake_root=$1
	shift
	printf '%s\n' "$*" >> "$toolchain_calls"
	[ "$1" = /sbin/apk ] || return 90
	shift
	if [ "$#" -eq 1 ] && [ "$1" = --version ]; then
		printf 'apk-tools %s, compiled for x86_64.\n' \
			"$(cat "$fake_root/apk-version")"
		return 0
	fi
	case " $* " in
		*' add --upgrade apk-tools '*)
			cp "$toolchain_binary" "$fake_root/sbin/apk" || return 91
			printf '%s\n' "$fake_upgrade_version" > "$fake_root/apk-version"
			return 0
			;;
	esac
	return 92
}

run_toolchain() {
	# Consumed by the sourced module.
	# shellcheck disable=SC2034
	work_dir=$toolchain_work
	# shellcheck disable=SC2034
	bootstrap=$toolchain_root
	# shellcheck disable=SC2034
	lock_file=$toolchain_lock
	# shellcheck disable=SC2034
	fake_upgrade_version=$2
	printf '%s\n' "$1" > "$toolchain_root/apk-version"
	printf 'signed bootstrap apk\n' > "$toolchain_root/sbin/apk"
	: > "$toolchain_calls"
	# shellcheck disable=SC2329
	chroot() { fake_chroot "$@"; }
	reproduce_locked_toolchain
}

expect_acceptance 'matching bootstrap toolchain' \
	inputs_function run_toolchain 3.0.7-r0 3.0.7-r0
! grep -Fq ' add ' "$toolchain_calls" ||
	fail 'matching bootstrap toolchain: apk-tools was reinstalled'

expect_acceptance 'reproduced toolchain' \
	inputs_function run_toolchain 3.0.6-r0 3.0.7-r0
cmp -s "$toolchain_root/sbin/apk" "$toolchain_binary" ||
	fail 'reproduced toolchain: the locked apk-tools was not installed'
grep -Fqx \
	'/sbin/apk --keys-dir /var/lib/ajo-inputs/keys --no-cache --no-logfile --no-network --repositories-file /var/lib/ajo-inputs/repositories-chroot add --upgrade apk-tools' \
	"$toolchain_calls" ||
	fail 'reproduced toolchain: install did not resolve offline from the locked mirror'

expect_rejection 'reproduced toolchain of another version' \
	'reproduced APK toolchain version does not match the lock' \
	inputs_function run_toolchain 3.0.6-r0 3.0.9-r0

# The materialization root comes from the command line: one exact, empty mount
# that only root can write to.
run_root_check() {
	# shellcheck disable=SC2034
	target=$1
	validate_materialization_root
}

# Succeed when a directory is the exact mount point of one mount.
is_mount() {
	awk -v target="$1" '$5 == target { count++ } END { exit count != 1 }' \
		/proc/self/mountinfo
}

root_link=$work/root-link
ln -s "$work" "$root_link"
expect_rejection 'symbolic link as materialization root' \
	'materialization root must be a canonical directory' \
	inputs_function run_root_check "$root_link"
user_root=$work/user-root
mkdir -m 0755 "$user_root"
[ "$(id -u)" -ne 0 ] || chown 65534 "$user_root"
expect_rejection 'materialization root owned by another user' \
	'materialization root must be owned by root with mode 0700 or 0755' \
	inputs_function run_root_check "$user_root"
if [ "$(stat -c '%u:%a' /proc)" = 0:555 ]; then
	expect_rejection 'materialization root with another mode' \
		'materialization root must be owned by root with mode 0700 or 0755' \
		inputs_function run_root_check /proc
fi
if [ "$(id -u)" -eq 0 ]; then
	unmounted_root=$work/unmounted-root
	mkdir -m 0755 "$unmounted_root"
else
	unmounted_root=/etc
fi
if [ "$(stat -c '%u:%a' "$unmounted_root")" = 0:755 ] &&
	! is_mount "$unmounted_root"
then
	expect_rejection 'unmounted materialization root' \
		'materialization root must be one exact mount' \
		inputs_function run_root_check "$unmounted_root"
fi
if [ "$(stat -c '%u:%a' /dev)" = 0:755 ] && is_mount /dev; then
	expect_rejection 'occupied materialization root' \
		'materialization root must be empty except for lost+found' \
		inputs_function run_root_check /dev
fi

# A private tmpfs in a mount namespace, and a user namespace where this user is
# root when it is not: an empty root, and the lost+found it may hold only when
# it is a directory no one but root can write to.
namespace_root=$work/namespace-root
mkdir "$namespace_root"
namespace_flags=-rm
[ "$(id -u)" -ne 0 ] || namespace_flags=-m
# The single-quoted script expands in the child shell.
# shellcheck disable=SC2016
run_namespace_root() {
	unshare "$namespace_flags" sh -c '
		. "$1/src/lib.sh"
		. "$1/src/inputs/root.sh"
		target=$2
		mount -t tmpfs -o mode=0755 ajo-test "$target" || exit 2
		found=$target/lost+found
		case $3 in
			none) ;;
			file) : > "$found" && chmod 0700 "$found" || exit 2 ;;
			other) mkdir -m 0700 "$found" && chown 65534 "$found" || exit 2 ;;
			*) mkdir -m "$3" "$found" || exit 2 ;;
		esac
		validate_materialization_root
	' sh "$root" "$namespace_root" "$1"
}
if unshare "$namespace_flags" true 2>/dev/null; then
	expect_acceptance 'empty materialization root' run_namespace_root none
	expect_acceptance 'materialization root with lost+found' \
		run_namespace_root 0700
	expect_rejection 'materialization root with a writable lost+found' \
		'materialization root must be empty except for lost+found' \
		run_namespace_root 0777
	expect_rejection 'materialization root with a lost+found file' \
		'materialization root must be empty except for lost+found' \
		run_namespace_root file
	# Only root can hand lost+found to another user; the user namespace maps
	# one uid.
	if [ "$(id -u)" -eq 0 ]; then
		expect_rejection 'materialization root with a lost+found of another user' \
			'materialization root must be empty except for lost+found' \
			run_namespace_root other
	fi
else
	log 'materialization root mounts skipped: no user namespace'
fi

# The command line refuses unsafe paths before it touches anything.
cache_target=$work/cache-target
cache_link=$work/cache-link
mkdir "$cache_target"
ln -s "$cache_target" "$cache_link"
expect_rejection 'symbolic link as cache' \
	'cache path must be a canonical directory' \
	"$subject" verify --cache "$cache_link"
[ -z "$(find "$cache_target" -mindepth 1)" ] ||
	fail 'symbolic link as cache: target was modified'
expect_rejection 'root cache' 'cache path must not be the filesystem root' \
	"$subject" verify --cache /
expect_rejection 'relative cache' 'cache path must be absolute' \
	"$subject" verify --cache cache
expect_rejection 'root materialization' \
	'materialization root must not be the filesystem root' \
	"$subject" materialize --cache "$cache_target" --root /
expect_rejection 'materialization root with unsupported characters' \
	'materialization root contains unsupported characters' \
	"$subject" materialize --cache "$cache_target" --root "$work/root target"
expect_rejection 'materialization root inside the cache' \
	'materialization root must be outside the input cache' \
	"$subject" materialize --cache "$cache_target" --root "$cache_target/root"
expect_rejection 'cache inside the materialization root' \
	'input cache must be outside the materialization root' \
	"$subject" materialize --cache "$cache_target" --root "$work"

# Root writes objects and temporaries into the cache, so only root may.
user_cache=$work/user-cache
mkdir -m 0700 "$user_cache"
[ "$(id -u)" -ne 0 ] || chown 65534 "$user_cache"
expect_rejection 'cache owned by another user' \
	'cache must be owned by root and not writable by group or others' \
	"$subject" verify --cache "$user_cache"
# Each write bit on its own, from a user namespace where this user is root and
# owns the cache when it is not root.
if [ "$(id -u)" -eq 0 ]; then
	set -- "$subject"
elif unshare -r true 2>/dev/null; then
	set -- unshare -r "$subject"
else
	set --
	log 'cache mode cases skipped: no user namespace'
fi
if [ "$#" -gt 0 ]; then
	for open_mode in 0775 0757; do
		open_cache=$work/open-cache-$open_mode
		mkdir "$open_cache"
		chmod "$open_mode" "$open_cache"
		expect_rejection "cache with mode $open_mode" \
			'cache must be owned by root and not writable by group or others' \
			"$@" verify --cache "$open_cache"
	done
fi
if [ "$(id -u)" -ne 0 ] && [ "$(stat -c '%u:%a' /etc)" = 0:755 ]; then
	expect_rejection 'unprivileged verify' \
		'root privileges are required to verify Alpine inputs' \
		"$subject" verify --cache /etc
fi

# The command refuses a symlinked source file, or module directory, before it
# sources or reads any of them.
guard_fixture=$work/guard
mkdir -p "$guard_fixture"
cp -R "$root/src" "$guard_fixture/src"
cat > "$work/external.sh" <<GUARD
#!/bin/sh
printf executed > "$work/executed"
GUARD
for guarded in lib.sh inputs/root.sh inputs/lock.sh inputs inputs.conf \
	providers/digitalocean.conf inputs.lock
do
	guarded_path=$guard_fixture/src/$guarded
	mv "$guarded_path" "$work/guarded.original"
	case $guarded in
		inputs) ln -s "$work/guarded.original" "$guarded_path" ;;
		*) ln -s "$work/external.sh" "$guarded_path" ;;
	esac
	set +e
	sh "$guard_fixture/src/inputs.sh" --help >"$stdout_file" 2>"$stderr_file"
	status=$?
	set -e
	[ ! -e "$work/executed" ] || fail "inputs.sh executed a symlinked $guarded"
	[ "$status" -eq 1 ] || fail "inputs.sh accepted a symlinked $guarded"
	grep -Fq 'invalid source file' "$stderr_file" ||
		fail "inputs.sh rejected a symlinked $guarded for the wrong reason"
	rm "$guarded_path"
	mv "$work/guarded.original" "$guarded_path"
done
log 'symlinked input sources rejected'
