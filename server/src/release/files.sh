#!/bin/sh
# Private release module; shares the command's validated context.
# shellcheck disable=SC2154
prefix_stream() {
	prefix=$1
	line=

	while IFS= read -r line || [ -n "$line" ]; do
		printf '%s%s\n' "$prefix" "$line"
	done
}

log() {
	printf '%s\n' "$@" | prefix_stream '[ajo] '
}

error() {
	printf '%s\n' "$@" | prefix_stream '[ajo] [error] ' >&2
}

die() {
	error "$@"
	exit 1
}

show_usage() {
	prefix=$1
	printf '%s%s\n' \
		"$prefix" 'usage: ./src/release.sh trust-create --output FILE --sequence N --previous-hash HASH|none --root ID --root ID --release-key ID PUBLIC_KEY FIRST RETIRE STATE [...]' \
		"$prefix" '       ./src/release.sh trust-sign --bundle FILE --roots FILE --identity FILE --root-id ID --signature FILE' \
		"$prefix" '       ./src/release.sh trust-accept --bundle FILE --signature FILE --roots FILE --root-id ID --state-dir DIR --high-water FILE --next-high-water FILE --allowed-signers FILE [--previous-bundle FILE] [--bootstrap]' \
		"$prefix" '       ./src/release.sh release-create --output FILE --lock FILE --manifest FILE --image FILE --key-id ID --trust FILE --trust-signature FILE --roots FILE --state-dir DIR --high-water FILE' \
		"$prefix" '       ./src/release.sh release-sign --release FILE --trust FILE --trust-signature FILE --roots FILE --state-dir DIR --high-water FILE --identity FILE --signature FILE --hash FILE' \
		"$prefix" '       ./src/release.sh release-verify --release FILE --signature FILE --hash FILE --trust FILE --trust-signature FILE --roots FILE --state-dir DIR --high-water FILE --lock FILE --manifest FILE --image FILE' \
		"$prefix" '       ./src/release.sh --help'
}

usage_error() {
	show_usage '[ajo] [error] ' >&2
	exit 2
}

cleanup() {
	cleanup_status=$?
	trap - EXIT HUP INT TERM
	set +e

	case ${publish_temp:-} in
		"$publish_parent"/.ajo-hostimage-release.*)
			[ -L "$publish_temp" ] ||
				rm -f -- "$publish_temp" ||
				cleanup_status=1
			;;
		'') ;;
		*)
			error 'refusing to remove an unexpected publication temporary'
			cleanup_status=1
			;;
	esac
	publish_temp=
	publish_parent=

	case ${work_dir:-} in
		/tmp/ajo-hostimage-release.*)
			rm -rf -- "$work_dir" || cleanup_status=1
			;;
		'') ;;
		*)
			error 'refusing to remove an unexpected work directory'
			cleanup_status=1
			;;
	esac
	work_dir=
	exit "$cleanup_status"
}

require_command() {
	command -v "$1" >/dev/null 2>&1 ||
		die "required command is unavailable: $1"
}

validate_identifier() {
	identifier=$1
	label=$2

	case $identifier in
		''|-*|*[!A-Za-z0-9._-]*) die "$label is invalid" ;;
	esac
	[ "${#identifier}" -le 64 ] || die "$label is too long"
}

validate_uint() {
	number=$1
	label=$2

	case $number in
		''|*[!0-9]*) die "$label must be an unsigned integer" ;;
		0) ;;
		0*) die "$label is not canonical" ;;
	esac
	[ "${#number}" -le 9 ] || die "$label is out of range"
}

validate_positive_uint() {
	validate_uint "$1" "$2"
	[ "$1" -gt 0 ] || die "$2 must be positive"
}

validate_hash() {
	hash_value=$1
	label=$2

	[ "${#hash_value}" -eq 64 ] || die "$label is not a SHA-256 digest"
	case $hash_value in
		*[!0-9a-f]*) die "$label is not a SHA-256 digest" ;;
	esac
}

validate_hash_or_none() {
	[ "$1" = none ] || validate_hash "$1" "$2"
}

validate_input_file() {
	input_file=$1
	label=$2

	case $input_file in
		/*) ;;
		*) die "$label path must be absolute" ;;
	esac
	[ -f "$input_file" ] || die "$label is unavailable"
	[ ! -L "$input_file" ] || die "$label must not be a symbolic link"
	input_resolved=$(realpath "$input_file") ||
		die "cannot resolve $label"
	[ "$input_resolved" = "$input_file" ] ||
		die "$label path must be canonical"
}

validate_private_identity() {
	validate_input_file "$1" 'signing identity'
	identity_mode=$(stat -c '%a' "$1") ||
		die 'cannot inspect signing identity permissions'
	case $identity_mode in
		[0-7][0-7][0-7]|[0-7][0-7][0-7][0-7]) ;;
		*) die 'signing identity has an unsupported mode' ;;
	esac
	identity_other=${identity_mode#"${identity_mode%?}"}
	identity_without_other=${identity_mode%?}
	identity_group=${identity_without_other#"${identity_without_other%?}"}
	case "$identity_group$identity_other" in
		*[1-7]*) die 'signing identity must not be accessible by group or world' ;;
	esac
}

validate_owned_directory() {
	directory=$1
	label=$2

	case $directory in
		/*) ;;
		*) die "$label path must be absolute" ;;
	esac
	[ "$directory" != / ] || die "$label must not be the filesystem root"
	[ -d "$directory" ] || die "$label is unavailable"
	[ ! -L "$directory" ] || die "$label must not be a symbolic link"
	directory_resolved=$(CDPATH='' cd -- "$directory" && pwd -P) ||
		die "cannot resolve $label"
	[ "$directory_resolved" = "$directory" ] ||
		die "$label path must be canonical"
	directory_owner=$(stat -c '%u' "$directory") ||
		die "cannot inspect $label owner"
	[ "$directory_owner" = "$(id -u)" ] ||
		die "$label must be owned by the current user"
	directory_mode=$(stat -c '%a' "$directory") ||
		die "cannot inspect $label permissions"
	case $directory_mode in
		[0-7][0-7][0-7]|[0-7][0-7][0-7][0-7]) ;;
		*) die "$label has an unsupported mode" ;;
	esac
	directory_other=${directory_mode#"${directory_mode%?}"}
	directory_without_other=${directory_mode%?}
	directory_group=${directory_without_other#"${directory_without_other%?}"}
	case "$directory_group$directory_other" in
		*[2367]*) die "$label must not be group/world-writable" ;;
	esac
}

validate_anchor_file() {
	anchor_file=$1
	anchor_label=$2

	validate_input_file "$anchor_file" "$anchor_label"
	anchor_owner=$(stat -c '%u' "$anchor_file") ||
		die "cannot inspect $anchor_label owner"
	[ "$anchor_owner" = "$(id -u)" ] ||
		die "$anchor_label must be owned by the current user"
	anchor_mode=$(stat -c '%a' "$anchor_file") ||
		die "cannot inspect $anchor_label permissions"
	case $anchor_mode in
		[0-7][0-7][0-7]|[0-7][0-7][0-7][0-7]) ;;
		*) die "$anchor_label has an unsupported mode" ;;
	esac
	anchor_other=${anchor_mode#"${anchor_mode%?}"}
	anchor_without_other=${anchor_mode%?}
	anchor_group=${anchor_without_other#"${anchor_without_other%?}"}
	case "$anchor_group$anchor_other" in
		*[2367]*) die "$anchor_label must not be group/world-writable" ;;
	esac
	anchor_parent=${anchor_file%/*}
	[ -n "$anchor_parent" ] || anchor_parent=/
	validate_owned_directory "$anchor_parent" "$anchor_label parent"
}

validate_output_path() {
	output_file=$1
	label=$2

	case $output_file in
		/*) ;;
		*) die "$label path must be absolute" ;;
	esac
	[ ! -e "$output_file" ] && [ ! -L "$output_file" ] ||
		die "$label already exists"
	output_parent=${output_file%/*}
	[ -n "$output_parent" ] || output_parent=/
	validate_owned_directory "$output_parent" "$label parent"
}

sha256_file() {
	hash_line=$(sha256sum -- "$1") || die "cannot hash $2"
	hash_value=${hash_line%% *}
	validate_hash "$hash_value" "$2 hash"
	printf '%s\n' "$hash_value"
}

stable_sha256() {
	stable_source=$1
	stable_label=$2
	validate_input_file "$stable_source" "$stable_label"
	stable_identity_before=$(stat -c '%d:%i:%u:%a:%s:%Y:%f' \
		"$stable_source") ||
		die "cannot inspect $stable_label identity"
	stable_hash_before=$(sha256_file "$stable_source" "$stable_label") ||
		die "cannot hash $stable_label"
	stable_hash_after=$(sha256_file "$stable_source" "$stable_label") ||
		die "cannot rehash $stable_label"
	stable_identity_after=$(stat -c '%d:%i:%u:%a:%s:%Y:%f' \
		"$stable_source") ||
		die "cannot recheck $stable_label identity"
	[ "$stable_identity_before" = "$stable_identity_after" ] &&
		[ "$stable_hash_before" = "$stable_hash_after" ] ||
		die "$stable_label changed while it was read"
	printf '%s\n' "$stable_hash_before"
}

stable_snapshot() {
	snapshot_source=$1
	snapshot_label=$2
	validate_input_file "$snapshot_source" "$snapshot_label"
	snapshot_index=$((snapshot_index + 1))
	snapshot_path=$work_dir/snapshot-$snapshot_index
	exec 3< "$snapshot_source" ||
		die "cannot open $snapshot_label"
	snapshot_descriptor=/proc/self/fd/3
	[ -f "$snapshot_descriptor" ] ||
		die "$snapshot_label descriptor is not a regular file"
	snapshot_identity_before=$(stat -L -c '%d:%i:%u:%a:%s:%Y:%f' \
		"$snapshot_descriptor") ||
		die "cannot inspect $snapshot_label identity"
	snapshot_hash_before=$(sha256_file "$snapshot_descriptor" "$snapshot_label")
	cp -- "$snapshot_descriptor" "$snapshot_path" ||
		die "cannot snapshot $snapshot_label"
	chmod 0400 "$snapshot_path" ||
		die "cannot protect $snapshot_label snapshot"
	snapshot_hash=$(sha256_file "$snapshot_path" "$snapshot_label snapshot")
	snapshot_hash_after=$(sha256_file "$snapshot_descriptor" "$snapshot_label")
	snapshot_identity_after=$(stat -L -c '%d:%i:%u:%a:%s:%Y:%f' \
		"$snapshot_descriptor") ||
		die "cannot recheck $snapshot_label identity"
	exec 3<&-
	[ "$snapshot_identity_before" = "$snapshot_identity_after" ] &&
		[ "$snapshot_hash_before" = "$snapshot_hash" ] &&
		[ "$snapshot_hash_after" = "$snapshot_hash" ] ||
		die "$snapshot_label changed while it was read"
}

publish_file() {
	source_file=$1
	output_file=$2
	label=$3

	validate_output_path "$output_file" "$label"
	output_parent=${output_file%/*}
	[ -n "$output_parent" ] || output_parent=/
	publish_parent=$output_parent
	publish_temp=$(mktemp "$publish_parent/.ajo-hostimage-release.XXXXXX") ||
		die "cannot create $label temporary"
	cp -- "$source_file" "$publish_temp" ||
		die "cannot prepare $label"
	chmod 0600 "$publish_temp" || die "cannot protect $label temporary"
	ln -- "$publish_temp" "$output_file" ||
		die "cannot publish $label create-only"
	rm -f -- "$publish_temp" || die "cannot remove $label temporary"
	publish_temp=
	publish_parent=
}

publish_file_or_match() {
	source_file=$1
	output_file=$2
	label=$3
	input_policy=$4

	if [ -e "$output_file" ] || [ -L "$output_file" ]; then
		case $input_policy in
			anchor) validate_anchor_file "$output_file" "$label" ;;
			regular) validate_input_file "$output_file" "$label" ;;
			*) die 'internal publication policy is invalid' ;;
		esac
		stable_snapshot "$output_file" "$label"
		existing_output=$snapshot_path
		cmp -s "$existing_output" "$source_file" ||
			die "$label already exists with different content"
	else
		publish_file "$source_file" "$output_file" "$label"
	fi
}

read_public_key() {
	public_file=$1
	stable_snapshot "$public_file" 'release public key'
	public_file=$snapshot_path

	public_type=
	public_blob=
	IFS=' ' read -r public_type public_blob _ < "$public_file" ||
		die 'cannot read release public key'
	case $public_type in
		ssh-*|ecdsa-*|sk-*) ;;
		*) die 'release public key type is unsupported' ;;
	esac
	case $public_blob in
		''|*[!A-Za-z0-9+/=]*) die 'release public key body is invalid' ;;
	esac
	printf '%s %s\n' "$public_type" "$public_blob" > "$work_dir/public-key" ||
		die 'cannot stage release public key'
	ssh-keygen -l -f "$work_dir/public-key" >/dev/null 2>&1 ||
		die 'release public key is invalid'
}
