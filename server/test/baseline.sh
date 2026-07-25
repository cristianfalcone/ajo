#!/bin/sh
set -eu

LC_ALL=C
PATH=/usr/sbin:/usr/bin:/sbin:/bin
export LC_ALL PATH

carriage_return=$(printf '\r')
session_dir=
session_identity=
output_dir=
output_identity=
output_created=false
output_committed=false

log() {
	printf '[ajo] %s\n' "$*"
}

warning() {
	printf '[ajo] [warning] %s\n' "$*" >&2
}

error() {
	printf '[ajo] [error] %s\n' "$*" >&2
}

show_help() {
	printf '%s\n' \
		'[ajo] usage: ./test/baseline.sh digitalocean --output DIR'
}

usage_error() {
	error 'usage: ./test/baseline.sh digitalocean --output DIR'
	exit 2
}

die() {
	error "$*"
	exit 1
}

is_uint() {
	case $1 in
		0|[1-9][0-9]*) return 0 ;;
		*) return 1 ;;
	esac
}

is_object_id() {
	case ${#1} in
		40|64) ;;
		*) return 1 ;;
	esac
	case $1 in
		*[!0-9a-f]*) return 1 ;;
	esac
}

sha256_file() {
	hash_line=$(sha256sum "$1" 2>/dev/null) || return 1
	hash_value=${hash_line%% *}
	[ "${#hash_value}" -eq 64 ] || return 1
	case $hash_value in
		*[!0-9a-f]*) return 1 ;;
	esac
	printf '%s\n' "$hash_value"
}

path_identity() {
	identity_path=$1
	[ -e "$identity_path" ] && [ ! -L "$identity_path" ] || return 1
	stat -c '%d:%i:%F' -- "$identity_path" 2>/dev/null
}

monotonic_ms() {
	awk '
		NR == 1 && $1 ~ /^[0-9]+[.][0-9]+$/ {
			split($1, part, ".")
			fraction = substr(part[2] "000", 1, 3)
			print (part[1] * 1000) + fraction
			found = 1
		}
		END { exit found ? 0 : 1 }
	' /proc/uptime
}

resolve_output() {
	requested_output=$1
	case $requested_output in
		*"
"*|*"$carriage_return"*) return 1 ;;
	esac
	case $requested_output in
		*/*)
			output_parent_input=${requested_output%/*}
			output_leaf=${requested_output##*/}
			[ -n "$output_parent_input" ] || output_parent_input=/
			;;
		*)
			output_parent_input=.
			output_leaf=$requested_output
			;;
	esac
	case $output_leaf in
		''|.|..|*[!A-Za-z0-9._-]*) return 1 ;;
	esac
	[ -d "$output_parent_input" ] && [ ! -L "$output_parent_input" ] ||
		return 1
	output_parent=$(CDPATH='' cd -- "$output_parent_input" 2>/dev/null &&
		pwd -P 2>/dev/null) || return 1
	if [ "$output_parent" = / ]; then
		output_dir=/$output_leaf
	else
		output_dir=$output_parent/$output_leaf
	fi
	[ ! -e "$output_dir" ] && [ ! -L "$output_dir" ]
}

trusted_output_parent() {
	output_parent_owner=$(stat -c '%u' -- "$output_parent" 2>/dev/null) ||
		return 1
	output_parent_mode=$(stat -c '%a' -- "$output_parent" 2>/dev/null) ||
		return 1
	case $output_parent_mode in
		[0-7][0-7][0-7]|[0-7][0-7][0-7][0-7]) ;;
		*) return 1 ;;
	esac
	output_parent_other=${output_parent_mode#"${output_parent_mode%?}"}
	output_parent_without_other=${output_parent_mode%?}
	output_parent_group=${output_parent_without_other#"${output_parent_without_other%?}"}
	if [ "$output_parent_owner" -eq 0 ] &&
		[ "$output_parent_group" -lt 2 ] &&
		[ "$output_parent_other" -lt 2 ]
	then
		return 0
	fi
	output_parent_special=${output_parent_mode%"${output_parent_mode#?}"}
	[ "$output_parent_owner" -eq 0 ] &&
		[ "$output_parent_special" = 1 ] &&
		[ "$output_parent_other" -ge 2 ]
}

remove_session() {
	[ -n "$session_dir" ] || return 0
	case $session_dir in
		/tmp/ajo-baseline.??????) ;;
		*) return 1 ;;
	esac
	current_identity=$(path_identity "$session_dir") || return 1
	[ "$current_identity" = "$session_identity" ] || return 1
	rm -rf -- "$session_dir"
	session_dir=
	session_identity=
}

remove_incomplete_output() {
	[ "$output_created" = true ] && [ "$output_committed" = false ] ||
		return 0
	current_identity=$(path_identity "$output_dir") || return 1
	[ "$current_identity" = "$output_identity" ] || return 1
	rm -rf -- "$output_dir"
	output_created=false
	output_identity=
}

cleanup() {
	cleanup_status=$?
	trap - EXIT HUP INT TERM
	set +e
	remove_incomplete_output || {
		error 'cannot remove the incomplete owned baseline output'
		cleanup_status=1
	}
	remove_session || {
		error 'cannot remove the owned baseline session'
		cleanup_status=1
	}
	exit "$cleanup_status"
}

require_commands() {
	missing_commands=
	for required_command in "$@"; do
		command -v "$required_command" >/dev/null 2>&1 ||
			missing_commands="$missing_commands $required_command"
	done
	[ -z "$missing_commands" ] ||
		die "required commands not found:$missing_commands"
}

run_repository_gate() {
	setpriv \
		--reuid="$gate_uid" \
		--regid="$gate_gid" \
		--clear-groups \
		--inh-caps=-all \
		--bounding-set=-all \
		--no-new-privs \
		env -i \
		HOME=/nonexistent \
		LOGNAME="$operator" \
		PATH="$PATH" \
		SHELL=/bin/ash \
		USER="$operator" \
		GIT_CONFIG_NOSYSTEM=1 \
		GIT_CONFIG_GLOBAL=/dev/null \
		"$repo_root/check.sh"
}

capture_source_state() {
	state_output=$1
	state_list=$session_dir/source-state.list
	state_raw=$session_dir/source-state.raw
	find "$source_root" -mindepth 1 -print > "$state_list" ||
		return 1
	sort "$state_list" > "$state_list.sorted" || return 1
	: > "$state_raw" || return 1
	while IFS= read -r source_entry || [ -n "$source_entry" ]; do
		case $source_entry in
			"$source_root"/*) relative_entry=${source_entry#"$source_root"/} ;;
			*) return 1 ;;
		esac
		entry_metadata=$(stat -c '%a:%u:%g:%F' -- "$source_entry") ||
			return 1
		if [ -f "$source_entry" ] && [ ! -L "$source_entry" ]; then
			entry_hash=$(sha256_file "$source_entry") || return 1
			printf 'file\t%s\t%s\t%s\n' \
				"$relative_entry" "$entry_metadata" "$entry_hash" \
				>> "$state_raw" || return 1
		elif [ -d "$source_entry" ] && [ ! -L "$source_entry" ]; then
			printf 'directory\t%s\t%s\n' \
				"$relative_entry" "$entry_metadata" \
				>> "$state_raw" || return 1
		elif [ -L "$source_entry" ]; then
			link_target=$(readlink "$source_entry") || return 1
			printf 'link\t%s\t%s\t%s\n' \
				"$relative_entry" "$entry_metadata" "$link_target" \
				>> "$state_raw" || return 1
		else
			return 1
		fi
	done < "$state_list.sorted"
	sort "$state_raw" > "$state_output" || return 1
	rm -f -- "$state_list" "$state_list.sorted" "$state_raw"
}

capture_builder_state() {
	state_output=$1
	state_raw=$session_dir/builder-state.raw
	: > "$state_raw" || return 1

	apk info -vv > "$session_dir/apk-state" 2>/dev/null || return 1
	awk '{ print "apk\t" $0 }' "$session_dir/apk-state" \
		>> "$state_raw" || return 1
	[ -f /etc/apk/world ] && [ ! -L /etc/apk/world ] || return 1
	awk '{ print "world\t" $0 }' /etc/apk/world \
		>> "$state_raw" || return 1

	for nbd_pid_file in /sys/block/nbd[0-9]*/pid; do
		[ -r "$nbd_pid_file" ] || continue
		nbd_name=${nbd_pid_file#/sys/block/}
		nbd_name=${nbd_name%/pid}
		IFS= read -r nbd_pid < "$nbd_pid_file" || return 1
		is_uint "$nbd_pid" && [ "$nbd_pid" -gt 0 ] || return 1
		nbd_size=$(blockdev --getsize64 "/dev/$nbd_name" 2>/dev/null) ||
			return 1
		printf 'nbd\t%s\t%s:%s\n' "$nbd_name" "$nbd_size" "$nbd_pid" \
			>> "$state_raw" || return 1
	done

	awk '
		$5 ~ "^/tmp/ajo-(image|inputs|hostimage-release)[.]"
		{
			print "mount\t" $5 "\t" $3
		}
	' /proc/self/mountinfo >> "$state_raw" || return 1

	for temporary_entry in \
		/tmp/ajo-image.* \
		/tmp/ajo-inputs.* \
		/tmp/ajo-hostimage-release.* \
		/tmp/ajo-baseline.*
	do
		[ -e "$temporary_entry" ] || [ -L "$temporary_entry" ] || continue
		temporary_identity=$(stat -c '%d:%i:%F' -- \
			"$temporary_entry" 2>/dev/null) || return 1
		printf 'entry\t%s\t%s\n' "$temporary_entry" "$temporary_identity" \
			>> "$state_raw" || return 1
	done

	cache_root=${AJO_INPUT_CACHE:-/var/cache/ajo-inputs}
	[ -d "$cache_root" ] && [ ! -L "$cache_root" ] || return 1
	cache_resolved=$(CDPATH='' cd -- "$cache_root" && pwd -P) ||
		return 1
	[ "$cache_resolved" = "$cache_root" ] || return 1
	find "$cache_root" -mindepth 0 -print \
		> "$session_dir/cache-state.list" || return 1
	sort "$session_dir/cache-state.list" \
		> "$session_dir/cache-state.sorted" || return 1
	while IFS= read -r cache_entry || [ -n "$cache_entry" ]; do
		[ ! -L "$cache_entry" ] || return 1
		cache_metadata=$(stat -c '%a:%u:%g:%s:%F' -- "$cache_entry") ||
			return 1
		if [ -f "$cache_entry" ]; then
			cache_hash=$(sha256_file "$cache_entry") || return 1
		else
			[ -d "$cache_entry" ] || return 1
			cache_hash=-
		fi
		printf 'cache\t%s\t%s\t%s\n' \
			"${cache_entry#"$cache_root"}" "$cache_metadata" "$cache_hash" \
			>> "$state_raw" || return 1
	done < "$session_dir/cache-state.sorted"

	sort "$state_raw" > "$state_output" || return 1
	rm -f -- \
		"$state_raw" \
		"$session_dir/apk-state" \
		"$session_dir/cache-state.list" \
		"$session_dir/cache-state.sorted"
}

validate_release_directory() {
	release_path=$1
	[ -d "$release_path" ] && [ ! -L "$release_path" ] || return 1
	expected_release_files='
checksums.sha256
checksums.sha512
image.qcow2.bz2
inputs.bundle
inputs.lock
manifest.tsv'
	release_count=0
	for release_entry in "$release_path"/* "$release_path"/.[!.]* \
		"$release_path"/..?*
	do
		[ -e "$release_entry" ] || [ -L "$release_entry" ] || continue
		[ -f "$release_entry" ] && [ ! -L "$release_entry" ] ||
			return 1
		release_name=${release_entry##*/}
		case "
$expected_release_files
" in
			*"
$release_name
"*) ;;
			*) return 1 ;;
		esac
		[ -s "$release_entry" ] || return 1
		release_count=$((release_count + 1))
	done
	[ "$release_count" -eq 6 ] || return 1
	(
		CDPATH='' cd -- "$release_path" &&
			sha256sum -c checksums.sha256 >/dev/null 2>&1 &&
			sha512sum -c checksums.sha512 >/dev/null 2>&1
	)
}

run_build() {
	build_label=$1
	build_log=$evidence_dir/build-$build_label.log
	build_before=$session_dir/builder-before-$build_label.tsv
	build_after=$session_dir/builder-after-$build_label.tsv
	source_before=$session_dir/source-before-$build_label.tsv
	source_after=$session_dir/source-after-$build_label.tsv

	capture_builder_state "$build_before" ||
		die "cannot inspect builder state before build $build_label"
	capture_source_state "$source_before" ||
		die "cannot inspect sealed source before build $build_label"
	build_started=$(monotonic_ms) ||
		die "cannot read build $build_label start clock"
	if (
		umask 022
		CDPATH='' cd -- "$source_root"
		unshare -n env \
			AJO_SOURCE_COMMIT="$source_commit" \
			AJO_SOURCE_TREE="$source_tree" \
			SOURCE_DATE_EPOCH="$source_date_epoch" \
			AJO_INPUT_CACHE="${AJO_INPUT_CACHE:-/var/cache/ajo-inputs}" \
			./build.sh digitalocean
	) > "$build_log" 2>&1
	then
		build_status=0
	else
		build_status=$?
	fi
	build_finished=$(monotonic_ms) ||
		die "cannot read build $build_label finish clock"
	build_duration=$((build_finished - build_started))
	[ "$build_status" -eq 0 ] ||
		die "DigitalOcean image build $build_label failed"

	release_count=0
	release_path=
	for build_output in "$source_root"/ajo-digitalocean-*; do
		[ -d "$build_output" ] && [ ! -L "$build_output" ] || continue
		release_count=$((release_count + 1))
		release_path=$build_output
	done
	[ "$release_count" -eq 1 ] ||
		die "build $build_label did not produce exactly one release"
	validate_release_directory "$release_path" ||
		die "build $build_label produced an invalid release directory"
	release_leaf=${release_path##*/}
	candidate_path=$session_dir/candidate-$build_label
	mv -- "$release_path" "$candidate_path" ||
		die "cannot retain build $build_label for comparison"
	for staging_entry in "$source_root"/.ajo-digitalocean.*; do
		[ ! -e "$staging_entry" ] && [ ! -L "$staging_entry" ] ||
			die "build $build_label left image publication staging"
	done

	capture_source_state "$source_after" ||
		die "cannot inspect sealed source after build $build_label"
	cmp -s "$source_before" "$source_after" ||
		die "build $build_label changed its sealed source"
	capture_builder_state "$build_after" ||
		die "cannot inspect builder state after build $build_label"
	cmp -s "$build_before" "$build_after" ||
		die "build $build_label changed packages, CAS, NBD, mounts, or temporary state"

	case $build_label in
		a)
			candidate_a=$candidate_path
			candidate_a_leaf=$release_leaf
			build_a_duration_ms=$build_duration
			;;
		b)
			candidate_b=$candidate_path
			candidate_b_leaf=$release_leaf
			build_b_duration_ms=$build_duration
			;;
		*) die 'internal build label is invalid' ;;
	esac
}

manifest_value() {
	manifest_file=$1
	manifest_key=$2
	awk -F '\t' -v key="$manifest_key" '
		$1 == key && NF == 2 {
			value = $2
			count++
		}
		END {
			if (count == 1) print value
			else exit 1
		}
	' "$manifest_file"
}

validate_manifest_nondeterminism() {
	awk -F '\t' '
		$1 == "nondeterministic_field" {
			if (NF != 2 || seen[$2]++)
				invalid = 1
			else
				count++
		}
		END {
			if (count != 3 ||
			    seen["artifact_size_bytes"] != 1 ||
			    seen["artifact_sha256"] != 1 ||
			    seen["artifact_sha512"] != 1)
				invalid = 1
			exit invalid
		}
	' "$1"
}

normalize_manifest() {
	input_manifest=$1
	output_manifest=$2
	awk -F '\t' '
		BEGIN { OFS = "\t" }
		$1 == "artifact_size_bytes" ||
		$1 == "artifact_sha256" ||
		$1 == "artifact_sha512" {
			if (NF != 2) invalid = 1
			$2 = "<declared-nondeterminism>"
		}
		{ print }
		END { exit invalid }
	' "$input_manifest" > "$output_manifest"
}

compare_candidates() {
	[ "$candidate_a_leaf" = "$candidate_b_leaf" ] ||
		die 'repeated builds produced different release identities'
	cmp -s "$candidate_a/inputs.lock" "$candidate_b/inputs.lock" ||
		die 'repeated builds produced different inputs.lock bytes'
	cmp -s "$candidate_a/inputs.bundle" "$candidate_b/inputs.bundle" ||
		die 'repeated builds produced different inputs.bundle bytes'
	validate_manifest_nondeterminism "$candidate_a/manifest.tsv" ||
		die 'image manifest does not declare the exact allowed nondeterminism'
	validate_manifest_nondeterminism "$candidate_b/manifest.tsv" ||
		die 'image manifest does not declare the exact allowed nondeterminism'

	if cmp -s "$candidate_a/image.qcow2.bz2" \
		"$candidate_b/image.qcow2.bz2"
	then
		artifact_comparison=byte-identical
		cmp -s "$candidate_a/manifest.tsv" "$candidate_b/manifest.tsv" ||
			die 'byte-identical artifacts have different manifests'
		manifest_comparison=byte-identical
		equivalence_status=byte-identical
	else
		artifact_comparison=not-byte-identical
		normalize_manifest "$candidate_a/manifest.tsv" \
			"$session_dir/manifest-a.normalized" ||
			die 'cannot normalize build A manifest'
		normalize_manifest "$candidate_b/manifest.tsv" \
			"$session_dir/manifest-b.normalized" ||
			die 'cannot normalize build B manifest'
		cmp -s "$session_dir/manifest-a.normalized" \
			"$session_dir/manifest-b.normalized" ||
			die 'repeated builds have unexplained structural differences'
		manifest_comparison=declared-differences-only
		equivalence_status=structural-equivalent
	fi

	cp -- "$candidate_a/manifest.tsv" "$evidence_dir/manifest-a.tsv"
	cp -- "$candidate_b/manifest.tsv" "$evidence_dir/manifest-b.tsv"
	cp -- "$candidate_a/inputs.lock" "$evidence_dir/inputs.lock"

	artifact_a_sha256=$(sha256_file "$candidate_a/image.qcow2.bz2") ||
		die 'cannot checksum build A artifact'
	artifact_b_sha256=$(sha256_file "$candidate_b/image.qcow2.bz2") ||
		die 'cannot checksum build B artifact'
	inputs_bundle_sha256=$(sha256_file "$candidate_a/inputs.bundle") ||
		die 'cannot checksum inputs.bundle'
	inputs_lock_sha256=$(sha256_file "$candidate_a/inputs.lock") ||
		die 'cannot checksum inputs.lock'
	rootfs_tree_sha256=$(manifest_value \
		"$candidate_a/manifest.tsv" rootfs_tree_sha256) ||
		die 'cannot read rootfs tree identity'
	builder_toolchain_sha256=$(manifest_value \
		"$candidate_a/manifest.tsv" builder_toolchain_sha256) ||
		die 'cannot read builder toolchain identity'
	rootfs_tree_scope=$(manifest_value \
		"$candidate_a/manifest.tsv" rootfs_tree_scope) ||
		die 'cannot read rootfs tree scope'
	[ "$rootfs_tree_scope" = \
		gnu-tar-path-content-owner-mode-mtime-link-device-xattrs-acls ] ||
		die 'rootfs tree scope is not the Phase 5 contract'
}

write_equivalence() {
	printf '%s\n' \
		"schema${tab}ajo.baseline.equivalence.v1" \
		"release_leaf${tab}$candidate_a_leaf" \
		"inputs_lock${tab}byte-identical" \
		"inputs_bundle${tab}byte-identical" \
		"artifact${tab}$artifact_comparison" \
		"manifest${tab}$manifest_comparison" \
		"guest_disk${tab}$guest_disk_status" \
		"qemu_format${tab}qcow2" \
		"qemu_virtual_size_bytes${tab}$artifact_qcow2_virtual_bytes" \
		"qemu_cluster_size_bytes${tab}$artifact_qcow2_cluster_bytes" \
		"allowed_difference${tab}artifact_size_bytes" \
		"allowed_difference${tab}artifact_sha256" \
		"allowed_difference${tab}artifact_sha512" \
		"result${tab}pass" \
		> "$evidence_dir/equivalence.tsv" ||
		die 'cannot write equivalence receipt'
}

setup_release_trust() {
	trust_log=$1
	key_dir=$session_dir/release-keys
	trust_state=$session_dir/release-state
	high_water_initial=$session_dir/release-high-water-initial
	high_water=$evidence_dir/release-high-water
	mkdir -m 0700 "$key_dir" "$trust_state" ||
		die 'cannot initialize release trust'
	printf '%s\n' \
		'schema=HostImageReleaseTrustHighWater/v1' \
		'sequence=0' \
		'trust_sha256=none' \
		'state_sha256=none' > "$high_water_initial" ||
		die 'cannot initialize release trust high-water'
	for key_name in root-primary root-spare release; do
		ssh-keygen -q -t ed25519 -N '' -C ajo-baseline-test-only \
			-f "$key_dir/$key_name" >> "$trust_log" 2>&1 ||
			die "cannot create ephemeral release key: $key_name"
	done
	awk '{ print "primary namespaces=\"ajo-hostimage-trust\" " $1 " " $2 }' \
		"$key_dir/root-primary.pub" > "$evidence_dir/release-roots"
	awk '{ print "spare namespaces=\"ajo-hostimage-trust\" " $1 " " $2 }' \
		"$key_dir/root-spare.pub" >> "$evidence_dir/release-roots"
	unshare -n "$release_tool" trust-create \
		--output "$evidence_dir/release-trust" \
		--sequence 1 \
		--previous-hash none \
		--root primary \
		--root spare \
		--release-key baseline "$key_dir/release.pub" 1 0 active \
		>> "$trust_log" 2>&1 ||
		die 'cannot create ephemeral release trust'
	unshare -n "$release_tool" trust-sign \
		--bundle "$evidence_dir/release-trust" \
		--roots "$evidence_dir/release-roots" \
		--identity "$key_dir/root-primary" \
		--root-id primary \
		--signature "$evidence_dir/release-trust.sig" \
		>> "$trust_log" 2>&1 ||
		die 'cannot sign ephemeral release trust'
	unshare -n "$release_tool" trust-accept \
		--bundle "$evidence_dir/release-trust" \
		--signature "$evidence_dir/release-trust.sig" \
		--roots "$evidence_dir/release-roots" \
		--root-id primary \
		--state-dir "$trust_state" \
		--high-water "$high_water_initial" \
		--next-high-water "$high_water" \
		--allowed-signers "$session_dir/release-allowed" \
		--bootstrap >> "$trust_log" 2>&1 ||
		die 'cannot accept ephemeral release trust'
}

verify_candidate() {
	verify_label=$1
	candidate_path=$2
	verify_log=$evidence_dir/verify-$verify_label.log
	release_file=$evidence_dir/release-$verify_label
	signature_file=$evidence_dir/release-$verify_label.sig
	hash_file=$evidence_dir/release-$verify_label.sha256

	[ -e "$verify_log" ] || : > "$verify_log"
	unshare -n "$release_tool" release-create \
		--output "$release_file" \
		--lock "$candidate_path/inputs.lock" \
		--inputs-bundle "$candidate_path/inputs.bundle" \
		--manifest "$candidate_path/manifest.tsv" \
		--image "$candidate_path/image.qcow2.bz2" \
		--key-id baseline \
		--trust "$evidence_dir/release-trust" \
		--trust-signature "$evidence_dir/release-trust.sig" \
		--roots "$evidence_dir/release-roots" \
		--state-dir "$trust_state" \
		--high-water "$high_water" >> "$verify_log" 2>&1 ||
		die "cannot create release envelope for build $verify_label"
	unshare -n "$release_tool" release-sign \
		--release "$release_file" \
		--trust "$evidence_dir/release-trust" \
		--trust-signature "$evidence_dir/release-trust.sig" \
		--roots "$evidence_dir/release-roots" \
		--state-dir "$trust_state" \
		--high-water "$high_water" \
		--identity "$key_dir/release" \
		--signature "$signature_file" \
		--hash "$hash_file" >> "$verify_log" 2>&1 ||
		die "cannot sign release envelope for build $verify_label"
	unshare -n "$release_tool" release-verify \
		--release "$release_file" \
		--signature "$signature_file" \
		--hash "$hash_file" \
		--trust "$evidence_dir/release-trust" \
		--trust-signature "$evidence_dir/release-trust.sig" \
		--roots "$evidence_dir/release-roots" \
		--state-dir "$trust_state" \
		--high-water "$high_water" \
		--lock "$candidate_path/inputs.lock" \
		--inputs-bundle "$candidate_path/inputs.bundle" \
		--manifest "$candidate_path/manifest.tsv" \
		--image "$candidate_path/image.qcow2.bz2" \
		>> "$verify_log" 2>&1 ||
		die "signed release verification failed for build $verify_label"
	verified_bundle_sha256=$(awk -F '=' '
		$1 == "inputs_bundle_sha256" && NF == 2 {
			value = $2
			count++
		}
		END {
			if (count == 1) print value
			else exit 1
		}
	' "$release_file") ||
		die "cannot read signed bundle identity for build $verify_label"
	is_object_id "$verified_bundle_sha256" ||
		die "signed bundle identity is invalid for build $verify_label"
	[ "${#verified_bundle_sha256}" -eq 64 ] ||
		die "signed bundle identity is invalid for build $verify_label"
	unshare -n "$source_root/inputs.sh" verify-bundle \
		"$candidate_path/inputs.bundle" \
		--sha256 "$verified_bundle_sha256" >> "$verify_log" 2>&1 ||
		die "inputs.bundle verification failed for build $verify_label"
}

qemu_info_number() {
	info_file=$1
	info_field=$2
	awk -v field="\"$info_field\"" '
		index($0, "    " field ":") == 1 {
			value = $0
			sub(/^[^:]*:[[:space:]]*/, "", value)
			sub(/,[[:space:]]*$/, "", value)
			count++
		}
		END {
			if (count == 1 && value ~ /^[0-9]+$/) print value
			else exit 1
		}
	' "$info_file"
}

qemu_info_format() {
	awk '
		/^    "format":[[:space:]]*"[^"]+",?[[:space:]]*$/ {
			value = $0
			sub(/^[^:]*:[[:space:]]*"/, "", value)
			sub(/",?[[:space:]]*$/, "", value)
			count++
		}
		END {
			if (count == 1) print value
			else exit 1
		}
	' "$1"
}

inspect_candidate() {
	inspect_label=$1
	inspect_path=$2
	decompressed=$session_dir/image-$inspect_label.qcow2
	qemu_info=$session_dir/qemu-info-$inspect_label.json
	qemu_log=$evidence_dir/qemu-img-$inspect_label.log
	: > "$qemu_log"
	bunzip2 -kc -- "$inspect_path/image.qcow2.bz2" \
		> "$decompressed" 2>> "$qemu_log" ||
		die "cannot decompress build $inspect_label artifact"
	qemu-img check "$decompressed" \
		>> "$qemu_log" 2>&1 ||
		die "qemu-img rejected build $inspect_label artifact"
	qemu-img info --output=json "$decompressed" > "$qemu_info" \
		2>> "$qemu_log" ||
		die "cannot inspect build $inspect_label artifact"
	cat "$qemu_info" >> "$qemu_log" ||
		die 'cannot retain qemu-img inspection'
	[ "$(qemu_info_format "$qemu_info")" = qcow2 ] ||
		die "build $inspect_label artifact is not qcow2"
	inspected_virtual_bytes=$(qemu_info_number \
		"$qemu_info" virtual-size) ||
		die "cannot read build $inspect_label virtual size"
	inspected_allocated_bytes=$(qemu_info_number \
		"$qemu_info" actual-size) ||
		die "cannot read build $inspect_label allocated size"
	inspected_cluster_bytes=$(qemu_info_number \
		"$qemu_info" cluster-size) ||
		die "cannot read build $inspect_label cluster size"
	inspected_source_bytes=$(stat -c '%s' -- \
		"$inspect_path/image.qcow2.bz2") ||
		die "cannot measure build $inspect_label compressed artifact"
	inspected_qcow2_bytes=$(stat -c '%s' -- "$decompressed") ||
		die "cannot measure build $inspect_label qcow2"
	for metric_value in \
		"$inspected_source_bytes" \
		"$inspected_qcow2_bytes" \
		"$inspected_allocated_bytes" \
		"$inspected_virtual_bytes" \
		"$inspected_cluster_bytes"
	do
		is_uint "$metric_value" ||
			die "build $inspect_label inspection produced an invalid metric"
	done
	rm -f -- "$qemu_info" ||
		die "cannot remove build $inspect_label qemu metadata"

	case $inspect_label in
		a)
			decompressed_a=$decompressed
			artifact_source_bytes=$inspected_source_bytes
			artifact_qcow2_bytes=$inspected_qcow2_bytes
			artifact_qcow2_allocated_bytes=$inspected_allocated_bytes
			artifact_qcow2_virtual_bytes=$inspected_virtual_bytes
			artifact_qcow2_cluster_bytes=$inspected_cluster_bytes
			filesystem_used_kib=$(manifest_value \
				"$candidate_a/manifest.tsv" rootfs_used_kib) ||
				die 'cannot read build A rootfs usage'
			package_count=$(manifest_value \
				"$candidate_a/manifest.tsv" package_count) ||
				die 'cannot read build A package count'
			if ! is_uint "$filesystem_used_kib" ||
				! is_uint "$package_count"; then
				die 'build A manifest produced an invalid metric'
			fi
			;;
		b)
			decompressed_b=$decompressed
			artifact_b_source_bytes=$inspected_source_bytes
			artifact_b_qcow2_bytes=$inspected_qcow2_bytes
			artifact_b_qcow2_allocated_bytes=$inspected_allocated_bytes
			artifact_b_qcow2_virtual_bytes=$inspected_virtual_bytes
			artifact_b_qcow2_cluster_bytes=$inspected_cluster_bytes
			;;
		*) die 'internal inspection label is invalid' ;;
	esac
}

compare_guest_disks() {
	[ "$artifact_qcow2_virtual_bytes" = \
		"$artifact_b_qcow2_virtual_bytes" ] ||
		die 'repeated builds expose different virtual disk sizes'
	[ "$artifact_qcow2_cluster_bytes" = \
		"$artifact_b_qcow2_cluster_bytes" ] ||
		die 'repeated builds use different qcow2 cluster sizes'
	qemu_compare_log=$evidence_dir/qemu-img-compare.log
	if qemu-img compare -f qcow2 -F qcow2 \
		"$decompressed_a" "$decompressed_b" \
		> "$qemu_compare_log" 2>&1
	then
		guest_disk_status=byte-identical
	else
		die 'repeated builds expose different guest-visible disk bytes'
	fi
	printf '%s\n' \
		"guest_disk_status=$guest_disk_status" \
		"virtual_size_bytes=$artifact_qcow2_virtual_bytes" \
		"cluster_size_bytes=$artifact_qcow2_cluster_bytes" \
		>> "$qemu_compare_log" ||
		die 'cannot retain guest disk comparison'
	rm -f -- "$decompressed_a" "$decompressed_b" ||
		die 'cannot remove decompressed comparison artifacts'
	decompressed_a=
	decompressed_b=
}

write_metrics() {
	printf '%s\n' \
		"schema${tab}ajo.baseline.metrics.v2" \
		"metric${tab}value${tab}unit" \
		"artifact_source_bytes${tab}$artifact_source_bytes${tab}bytes" \
		"artifact_qcow2_bytes${tab}$artifact_qcow2_bytes${tab}bytes" \
		"artifact_qcow2_allocated_bytes${tab}$artifact_qcow2_allocated_bytes${tab}bytes" \
		"artifact_qcow2_virtual_bytes${tab}$artifact_qcow2_virtual_bytes${tab}bytes" \
		"artifact_b_source_bytes${tab}$artifact_b_source_bytes${tab}bytes" \
		"artifact_b_qcow2_bytes${tab}$artifact_b_qcow2_bytes${tab}bytes" \
		"artifact_b_qcow2_allocated_bytes${tab}$artifact_b_qcow2_allocated_bytes${tab}bytes" \
		"artifact_b_qcow2_virtual_bytes${tab}$artifact_b_qcow2_virtual_bytes${tab}bytes" \
		"filesystem_used_kib${tab}$filesystem_used_kib${tab}KiB" \
		"package_count${tab}$package_count${tab}count" \
		"build_a_duration_ms${tab}$build_a_duration_ms${tab}ms" \
		"build_b_duration_ms${tab}$build_b_duration_ms${tab}ms" \
		> "$evidence_dir/metrics.tsv"
}

write_budgets() {
	if awk -F '\t' -v metrics="$evidence_dir/metrics.tsv" '
		FILENAME == metrics {
			if (FNR > 2)
				actual[$1] = $2
			next
		}
		$1 == "meta" && $2 == "budgets_schema" {
			schema = $3
		}
		$1 == "metric" {
			count++
			name[count] = $2
			enforcement[$2] = $5
			comparator[$2] = $6
			limit[$2] = $7
		}
		END {
			print "schema\t" schema
			print "metric\tenforcement\tcomparator\tlimit\tactual\tresult"
			hard_failed = 0
			for (row = 1; row <= count; row++) {
				key = name[row]
				if (comparator[key] == "le")
					result = actual[key] <= limit[key] ? "pass" : "fail"
				else
					result = actual[key] >= limit[key] ? "pass" : "fail"
				if (enforcement[key] == "hard" && result != "pass")
					hard_failed = 1
				print key "\t" enforcement[key] "\t" comparator[key] \
					"\t" limit[key] "\t" actual[key] "\t" result
			}
			print "result\t" (hard_failed ? "fail" : "pass")
			exit hard_failed
		}
	' "$evidence_dir/metrics.tsv" "$contract_file" \
		> "$evidence_dir/budgets.tsv"
	then
		budget_status=0
	else
		budget_status=$?
	fi
	case $budget_status in
		0) ;;
		1) die 'a hard Phase 5 baseline budget was exceeded' ;;
		*) die 'cannot evaluate Phase 5 baseline budgets' ;;
	esac
	if awk -F '\t' '
		$2 == "monitor" && $6 == "fail" { found = 1 }
		END { exit found ? 0 : 1 }
	' "$evidence_dir/budgets.tsv"
	then
		warning 'one or more Phase 5 monitor budgets were exceeded'
	fi
}

write_manifest() {
	printf '%s\n' \
		"schema${tab}ajo.baseline.digitalocean.v4" \
		"contract_sha256${tab}$contract_sha256" \
		"source_commit${tab}$source_commit" \
		"source_tree${tab}$source_tree" \
		"provider${tab}digitalocean" \
		"profile${tab}ajo.baseline.digitalocean.phase5.v1" \
		"build_count${tab}2" \
		"network_status${tab}isolated" \
		"inputs_bundle_status${tab}pass" \
		"release_status${tab}pass" \
		"equivalence_status${tab}$equivalence_status" \
		"guest_disk_status${tab}$guest_disk_status" \
		"artifact_a_sha256${tab}$artifact_a_sha256" \
		"artifact_b_sha256${tab}$artifact_b_sha256" \
		"inputs_bundle_sha256${tab}$inputs_bundle_sha256" \
		"inputs_lock_sha256${tab}$inputs_lock_sha256" \
		"rootfs_tree_sha256${tab}$rootfs_tree_sha256" \
		"builder_toolchain_sha256${tab}$builder_toolchain_sha256" \
		"rootfs_tree_scope${tab}$rootfs_tree_scope" \
		"repository_status${tab}pass" \
		"build_status${tab}pass" \
		"inspection_status${tab}pass" \
		"cleanup_status${tab}pass" \
		"budget_status${tab}pass" \
		"result${tab}pass" \
		> "$evidence_dir/manifest.tsv"
}

write_checksums() {
	checksum_files=$(awk -F '\t' '
		$1 == "file" && $2 == "required" &&
		    $3 != "checksums.sha256" { print $3 }
	' "$contract_file") ||
		die 'cannot read baseline evidence contract'
	: > "$evidence_dir/checksums.sha256" ||
		die 'cannot initialize baseline checksums'
	while IFS= read -r evidence_file || [ -n "$evidence_file" ]; do
		[ -n "$evidence_file" ] || continue
		[ -f "$evidence_dir/$evidence_file" ] &&
			[ -s "$evidence_dir/$evidence_file" ] &&
			[ ! -L "$evidence_dir/$evidence_file" ] ||
			die "required baseline evidence is missing: $evidence_file"
		(
			CDPATH='' cd -- "$evidence_dir"
			sha256sum "$evidence_file"
		) >> "$evidence_dir/checksums.sha256" ||
			die 'cannot checksum baseline evidence'
	done <<EOF
$checksum_files
EOF
}

publish_evidence() {
	mkdir -m 0700 "$output_dir" ||
		die 'cannot reserve baseline output'
	output_created=true
	output_identity=$(path_identity "$output_dir") ||
		die 'cannot identify baseline output'
	for evidence_file in "$evidence_dir"/*; do
		[ -f "$evidence_file" ] && [ ! -L "$evidence_file" ] ||
			die 'baseline evidence staging contains an invalid entry'
		cp -- "$evidence_file" "$output_dir/${evidence_file##*/}" ||
			die 'cannot publish baseline evidence'
	done
	"$verifier_file" "$output_dir" ||
		die 'published baseline evidence failed independent verification'
	for published_file in "$output_dir"/*; do
		chown "$gate_uid:$gate_gid" "$published_file" ||
			die 'cannot deliver baseline evidence'
		chmod 0644 "$published_file" ||
			die 'cannot set baseline evidence permissions'
	done
	chown "$gate_uid:$gate_gid" "$output_dir" ||
		die 'cannot deliver baseline output directory'
	chmod 0755 "$output_dir" ||
		die 'cannot set baseline output permissions'
	output_committed=true
	log "baseline evidence: $output_dir"
}

if [ "$#" -eq 1 ] && [ "$1" = --help ]; then
	show_help
	exit 0
fi
[ "$#" -eq 3 ] && [ "$1" = digitalocean ] &&
	[ "$2" = --output ] && [ -n "$3" ] || usage_error

case $0 in
	*/*) script_dir=${0%/*} ;;
	*) script_dir=. ;;
esac
script_dir=$(CDPATH='' cd -- "$script_dir" && pwd -P) ||
	die 'cannot resolve baseline module directory'
repo_root=$(CDPATH='' cd -- "$script_dir/.." && pwd -P) ||
	die 'cannot resolve repository root'
[ "$script_dir" = "$repo_root/test" ] ||
	die 'baseline module is outside the repository test directory'

[ "$(id -u)" -eq 0 ] ||
	die 'baseline execution requires root'
operator=${DOAS_USER:-}
case $operator in
	''|root|-*|*[!A-Za-z0-9_.-]*)
		die 'baseline execution requires a non-root doas operator'
		;;
esac
require_commands \
	apk awk blockdev bunzip2 cat chmod chown cmp cp env find git id mkdir \
	mktemp mv qemu-img readlink realpath rm setpriv sha256sum sha512sum \
	sort ssh-keygen stat tar unshare
gate_uid=$(id -u "$operator") ||
	die 'cannot resolve baseline operator uid'
gate_gid=$(id -g "$operator") ||
	die 'cannot resolve baseline operator gid'
checkout_uid=$(stat -c '%u' -- "$repo_root") ||
	die 'cannot inspect repository ownership'
is_uint "$gate_uid" && is_uint "$gate_gid" && is_uint "$checkout_uid" &&
	[ "$gate_uid" -gt 0 ] && [ "$gate_gid" -gt 0 ] &&
	[ "$gate_uid" = "$checkout_uid" ] ||
	die 'baseline checkout must belong to the non-root doas operator'

repo_git() {
	setpriv \
		--reuid="$gate_uid" \
		--regid="$gate_gid" \
		--clear-groups \
		--inh-caps=-all \
		--bounding-set=-all \
		--no-new-privs \
		env -i \
		HOME=/nonexistent \
		LOGNAME="$operator" \
		PATH="$PATH" \
		SHELL=/bin/ash \
		USER="$operator" \
		GIT_CONFIG_NOSYSTEM=1 \
		GIT_CONFIG_GLOBAL=/dev/null \
		GIT_NO_REPLACE_OBJECTS=1 \
		git \
		-c "safe.directory=$repo_root" \
		-c core.hooksPath=/dev/null \
		-c core.fsmonitor=false \
		-C "$repo_root" "$@"
}

verified_repo_root=$(repo_git rev-parse --show-toplevel 2>/dev/null) ||
	die 'cannot verify repository root'
[ "$verified_repo_root" = "$repo_root" ] ||
	die 'baseline source path is not the repository root'
resolve_output "$3" ||
	die 'baseline output must be a new safe directory'
case $output_dir/ in
	"$repo_root/"*) die 'baseline output must be outside the repository' ;;
esac
trusted_output_parent ||
	die 'baseline output parent must be root-owned and non-writable or sticky'

repository_changes=$(repo_git status --porcelain \
	--untracked-files=all 2>/dev/null) ||
	die 'cannot inspect repository state'
[ -z "$repository_changes" ] ||
	die 'baseline requires a clean repository'
source_commit=$(repo_git rev-parse --verify 'HEAD^{commit}') ||
	die 'cannot resolve source commit'
source_tree=$(repo_git rev-parse --verify "$source_commit^{tree}") ||
	die 'cannot resolve source tree'
source_date_epoch=$(repo_git show -s --format=%ct "$source_commit") ||
	die 'cannot resolve source commit timestamp'
is_object_id "$source_commit" ||
	die 'source provenance is invalid'
is_object_id "$source_tree" ||
	die 'source provenance is invalid'
[ "${#source_commit}" -eq "${#source_tree}" ] ||
	die 'source provenance is invalid'
is_uint "$source_date_epoch" ||
	die 'source provenance is invalid'

trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
umask 077
session_dir=$(mktemp -d /tmp/ajo-baseline.XXXXXX) ||
	die 'cannot create private baseline session'
case $session_dir in
	/tmp/ajo-baseline.??????) ;;
	*) die 'mktemp returned an unsafe baseline session path' ;;
esac
chmod 0700 "$session_dir" ||
	die 'cannot secure private baseline session'
session_identity=$(path_identity "$session_dir") ||
	die 'cannot identify private baseline session'
evidence_dir=$session_dir/evidence
source_root=$session_dir/source
mkdir -m 0700 "$evidence_dir" "$source_root" ||
	die 'cannot initialize private baseline session'
tab=$(printf '\tX')
tab=${tab%X}

run_repository_gate > "$evidence_dir/repository-check.log" 2>&1 ||
	die 'repository gate failed'
repo_git archive --format=tar "$source_commit" \
	> "$session_dir/source.tar" ||
	die 'cannot archive sealed baseline source'
tar -xf "$session_dir/source.tar" -C "$source_root" ||
	die 'cannot extract sealed baseline source'
rm -f -- "$session_dir/source.tar" ||
	die 'cannot remove sealed source archive'

contract_file=$source_root/test/baseline-contract.tsv
verifier_file=$source_root/test/baseline-verify.sh
release_tool=$source_root/hostimage-release.sh
for executable_file in \
	"$source_root/build.sh" \
	"$source_root/inputs.sh" \
	"$release_tool" \
	"$verifier_file"
do
	[ -f "$executable_file" ] && [ ! -L "$executable_file" ] &&
		[ -x "$executable_file" ] ||
		die 'sealed baseline executable is unavailable'
done
[ -f "$contract_file" ] && [ ! -L "$contract_file" ] ||
	die 'sealed baseline contract is unavailable'
contract_sha256=$(sha256_file "$contract_file") ||
	die 'cannot checksum sealed baseline contract'

run_build a
run_build b
setup_release_trust "$evidence_dir/verify-a.log"
verify_candidate a "$candidate_a"
verify_candidate b "$candidate_b"
compare_candidates
inspect_candidate a "$candidate_a"
inspect_candidate b "$candidate_b"
compare_guest_disks
write_equivalence

capture_builder_state "$session_dir/builder-final.tsv" ||
	die 'cannot inspect final builder state'
cmp -s "$session_dir/builder-before-a.tsv" \
	"$session_dir/builder-final.tsv" ||
	die 'baseline left packages, CAS, NBD, mounts, or temporary state'

write_metrics
write_budgets
write_manifest
write_checksums
checksums_sha256=$(sha256_file "$evidence_dir/checksums.sha256") ||
	die 'cannot checksum baseline evidence index'
printf '%s\n' \
	"schema${tab}ajo.baseline.commit.v1" \
	"result${tab}pass" \
	"checksums_sha256${tab}$checksums_sha256" \
	> "$evidence_dir/commit.tsv" ||
	die 'cannot write baseline commit marker'
"$verifier_file" "$evidence_dir" ||
	die 'staged baseline evidence failed independent verification'
publish_evidence
