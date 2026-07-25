#!/bin/sh
# Create and verify offline-signed Ajo HostImage releases and release trust.
set -eu
PATH=/usr/sbin:/usr/bin:/sbin:/bin
export LC_ALL=C PATH

release_namespace=ajo-hostimage
trust_namespace=ajo-hostimage-trust
work_dir=
publish_temp=
publish_parent=
snapshot_index=0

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
		"$prefix" 'usage: ./hostimage-release.sh trust-create --output FILE --sequence N --previous-hash HASH|none --root ID --root ID --release-key ID PUBLIC_KEY FIRST RETIRE STATE [...]' \
		"$prefix" '       ./hostimage-release.sh trust-sign --bundle FILE --roots FILE --identity FILE --root-id ID --signature FILE' \
		"$prefix" '       ./hostimage-release.sh trust-accept --bundle FILE --signature FILE --roots FILE --root-id ID --state-dir DIR --high-water FILE --next-high-water FILE --allowed-signers FILE [--previous-bundle FILE] [--bootstrap]' \
		"$prefix" '       ./hostimage-release.sh release-create --output FILE --lock FILE --inputs-bundle FILE --manifest FILE --image FILE --key-id ID --trust FILE --trust-signature FILE --roots FILE --state-dir DIR --high-water FILE' \
		"$prefix" '       ./hostimage-release.sh release-sign --release FILE --trust FILE --trust-signature FILE --roots FILE --state-dir DIR --high-water FILE --identity FILE --signature FILE --hash FILE' \
		"$prefix" '       ./hostimage-release.sh release-verify --release FILE --signature FILE --hash FILE --trust FILE --trust-signature FILE --roots FILE --state-dir DIR --high-water FILE --lock FILE --inputs-bundle FILE --manifest FILE --image FILE' \
		"$prefix" '       ./hostimage-release.sh --help'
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

parse_trust() {
	trust_file=$1
	trust_prefix=$2
	stable_snapshot "$trust_file" 'trust bundle'
	trust_file=$snapshot_path
	printf '%s\n' "$trust_file" > "$work_dir/$trust_prefix.path"

	trust_meta=$work_dir/$trust_prefix.meta
	trust_roots=$work_dir/$trust_prefix.roots
	trust_keys=$work_dir/$trust_prefix.keys
	trust_canonical=$work_dir/$trust_prefix.canonical
	: > "$trust_roots"
	: > "$trust_keys"

	trust_line_number=0
	trust_sequence=
	trust_previous_hash=
	trust_phase=root
	while IFS= read -r trust_line || [ -n "$trust_line" ]; do
		trust_line_number=$((trust_line_number + 1))
		case $trust_line_number in
			1)
				[ "$trust_line" = 'schema=HostImageReleaseTrust/v1' ] ||
					die 'trust bundle schema is invalid'
				;;
			2)
				case $trust_line in
					sequence=*) trust_sequence=${trust_line#sequence=} ;;
					*) die 'trust bundle sequence field is invalid' ;;
				esac
				validate_positive_uint "$trust_sequence" 'trust sequence'
				;;
			3)
				case $trust_line in
					previous_hash=*)
						trust_previous_hash=${trust_line#previous_hash=}
						;;
					*) die 'trust bundle previous hash field is invalid' ;;
				esac
				validate_hash_or_none "$trust_previous_hash" \
					'trust previous hash'
				;;
			*)
				case $trust_line in
					root=*)
						[ "$trust_phase" = root ] ||
							die 'trust roots must precede release keys'
						trust_root=${trust_line#root=}
						validate_identifier "$trust_root" 'trust root ID'
						printf '%s\n' "$trust_root" >> "$trust_roots"
						;;
					release_key=*)
						trust_phase=key
						trust_key=${trust_line#release_key=}
						key_id=
						key_type=
						key_blob=
						key_namespace=
						key_first=
						key_retire=
						key_state=
						key_extra=
						IFS='|' read -r key_id key_type key_blob \
							key_namespace key_first key_retire key_state \
							key_extra <<-EOF
						$trust_key
						EOF
						[ -z "$key_extra" ] ||
							die 'trust release key has too many fields'
						validate_identifier "$key_id" 'release key ID'
						case $key_type in
							ssh-*|ecdsa-*|sk-*) ;;
							*) die 'trust release key type is unsupported' ;;
						esac
						case $key_blob in
							''|*[!A-Za-z0-9+/=]*)
								die 'trust release key body is invalid'
								;;
						esac
						printf '%s %s\n' "$key_type" "$key_blob" \
							> "$work_dir/trust-key-check"
						ssh-keygen -l -f "$work_dir/trust-key-check" \
							>/dev/null 2>&1 ||
							die 'trust release key is invalid'
						[ "$key_namespace" = "$release_namespace" ] ||
							die 'trust release key namespace is invalid'
						validate_positive_uint "$key_first" \
							'release key first generation'
						[ "$key_first" -le "$trust_sequence" ] ||
							die 'release key starts after trust generation'
						validate_uint "$key_retire" \
							'release key retirement generation'
						case $key_state in
							active)
								[ "$key_retire" -eq 0 ] ||
									die 'active release key has a retirement generation'
								;;
							retiring)
								[ "$key_retire" -gt "$key_first" ] &&
									[ "$key_retire" -le "$trust_sequence" ] ||
									die 'retiring release key has an invalid retirement generation'
								;;
							revoked)
								[ "$key_retire" -eq 0 ] ||
									die 'revoked release key has a retirement generation'
								;;
							*) die 'trust release key state is invalid' ;;
						esac
						printf '%s|%s|%s|%s|%s|%s|%s\n' \
							"$key_id" "$key_type" "$key_blob" \
							"$key_namespace" "$key_first" "$key_retire" \
							"$key_state" >> "$trust_keys"
						;;
					*) die 'trust bundle contains an unknown field' ;;
				esac
				;;
		esac
	done < "$trust_file"

	[ "$trust_line_number" -ge 6 ] || die 'trust bundle is incomplete'
	[ "$(wc -l < "$trust_roots")" -ge 2 ] ||
		die 'trust bundle requires at least two release roots'
	[ -s "$trust_keys" ] || die 'trust bundle has no release keys'
	sort -u "$trust_roots" > "$work_dir/$trust_prefix.roots.sorted"
	sort -u "$trust_keys" > "$work_dir/$trust_prefix.keys.sorted"
	[ "$(wc -l < "$trust_roots")" -eq \
		"$(wc -l < "$work_dir/$trust_prefix.roots.sorted")" ] ||
		die 'trust bundle repeats a root ID'
	[ "$(wc -l < "$trust_keys")" -eq \
		"$(wc -l < "$work_dir/$trust_prefix.keys.sorted")" ] ||
		die 'trust bundle repeats a release key'
	cut -d '|' -f 1 "$trust_keys" |
		sort -u > "$work_dir/$trust_prefix.key-ids"
	[ "$(wc -l < "$trust_keys")" -eq \
		"$(wc -l < "$work_dir/$trust_prefix.key-ids")" ] ||
		die 'trust bundle repeats a release key ID'
	cut -d '|' -f 2,3 "$trust_keys" |
		sort -u > "$work_dir/$trust_prefix.key-materials"
	[ "$(wc -l < "$trust_keys")" -eq \
		"$(wc -l < "$work_dir/$trust_prefix.key-materials")" ] ||
		die 'release key IDs must use distinct public keys'

	{
		printf '%s\n' \
			'schema=HostImageReleaseTrust/v1' \
			"sequence=$trust_sequence" \
			"previous_hash=$trust_previous_hash"
		sed 's/^/root=/' "$work_dir/$trust_prefix.roots.sorted"
		sed 's/^/release_key=/' "$work_dir/$trust_prefix.keys.sorted"
	} > "$trust_canonical"
	cmp -s "$trust_file" "$trust_canonical" ||
		die 'trust bundle is not canonical'
	printf '%s\n%s\n' "$trust_sequence" "$trust_previous_hash" > "$trust_meta"
}

trust_sequence_of() {
	sed -n '1p' "$work_dir/$1.meta"
}

trust_previous_of() {
	sed -n '2p' "$work_dir/$1.meta"
}

trust_path_of() {
	sed -n '1p' "$work_dir/$1.path"
}

trust_key_line() {
	key_lookup_id=$2
	key_match=
	key_count=0
	while IFS= read -r key_candidate || [ -n "$key_candidate" ]; do
		case $key_candidate in
			"$key_lookup_id|"*)
				key_match=$key_candidate
				key_count=$((key_count + 1))
				;;
		esac
	done < "$work_dir/$1.keys"
	[ "$key_count" -eq 1 ] || return 1
	printf '%s\n' "$key_match"
}

split_key_line() {
	key_line=$1
	key_id=
	key_type=
	key_blob=
	key_namespace=
	key_first=
	key_retire=
	key_state=
	key_extra=
	IFS='|' read -r key_id key_type key_blob key_namespace key_first \
		key_retire key_state key_extra <<-EOF
	$key_line
	EOF
	[ -z "$key_extra" ] || die 'internal release key parse failed'
}

parse_high_water() {
	high_water_input=$1
	validate_anchor_file "$high_water_input" 'durable trust high-water'
	stable_snapshot "$high_water_input" 'durable trust high-water'
	parsed_high_water_file=$snapshot_path

	high_water_schema=
	high_water_sequence_field=
	high_water_hash_field=
	high_water_state_hash_field=
	high_water_extra=
	{
		IFS= read -r high_water_schema || :
		IFS= read -r high_water_sequence_field || :
		IFS= read -r high_water_hash_field || :
		IFS= read -r high_water_state_hash_field || :
		IFS= read -r high_water_extra || :
	} < "$parsed_high_water_file"
	[ "$high_water_schema" = \
		'schema=HostImageReleaseTrustHighWater/v1' ] ||
		die 'durable trust high-water schema is invalid'
	case $high_water_sequence_field in
		sequence=*)
			high_water_sequence=${high_water_sequence_field#sequence=}
			;;
		*) die 'durable trust high-water sequence is invalid' ;;
	esac
	validate_uint "$high_water_sequence" 'durable trust high-water sequence'
	case $high_water_hash_field in
		trust_sha256=*)
			high_water_hash=${high_water_hash_field#trust_sha256=}
			;;
		*) die 'durable trust high-water hash is invalid' ;;
	esac
	case $high_water_state_hash_field in
		state_sha256=*)
			high_water_state_hash=${high_water_state_hash_field#state_sha256=}
			;;
		*) die 'durable trust high-water state hash is invalid' ;;
	esac
	if [ "$high_water_sequence" -eq 0 ]; then
		[ "$high_water_hash" = none ] ||
			die 'empty durable trust high-water must use hash none'
		[ "$high_water_state_hash" = none ] ||
			die 'empty durable trust high-water must use state hash none'
	else
		validate_hash "$high_water_hash" 'durable trust high-water hash'
		validate_hash "$high_water_state_hash" \
			'durable trust high-water state hash'
	fi
	[ -z "$high_water_extra" ] ||
		die 'durable trust high-water has extra fields'
	{
		printf '%s\n' \
			'schema=HostImageReleaseTrustHighWater/v1' \
			"sequence=$high_water_sequence" \
			"trust_sha256=$high_water_hash" \
			"state_sha256=$high_water_state_hash"
	} > "$work_dir/high-water.canonical"
	cmp -s "$parsed_high_water_file" "$work_dir/high-water.canonical" ||
		die 'durable trust high-water is not canonical'
}

parse_state_file() {
	state_file=$1
	stable_snapshot "$state_file" 'trust state'
	state_file=$snapshot_path

	state_schema=
	state_sequence=
	state_hash=
	state_previous=
	state_previous_record_hash=
	state_root=
	state_signature_hash=
	state_roots_hash=
	state_extra=
	{
		IFS= read -r state_schema || :
		IFS= read -r state_sequence || :
		IFS= read -r state_hash || :
		IFS= read -r state_previous || :
		IFS= read -r state_previous_record_hash || :
		IFS= read -r state_root || :
		IFS= read -r state_signature_hash || :
		IFS= read -r state_roots_hash || :
		IFS= read -r state_extra || :
	} < "$state_file"
	[ "$state_schema" = 'schema=HostImageReleaseTrustState/v1' ] ||
		die 'trust state schema is invalid'
	case $state_sequence in
		sequence=*) state_sequence=${state_sequence#sequence=} ;;
		*) die 'trust state sequence is invalid' ;;
	esac
	validate_positive_uint "$state_sequence" 'trust state sequence'
	case $state_hash in
		trust_sha256=*) state_hash=${state_hash#trust_sha256=} ;;
		*) die 'trust state hash is invalid' ;;
	esac
	validate_hash "$state_hash" 'trust state hash'
	case $state_previous in
		previous_hash=*) state_previous=${state_previous#previous_hash=} ;;
		*) die 'trust state previous hash is invalid' ;;
	esac
	validate_hash_or_none "$state_previous" 'trust state previous hash'
	case $state_previous_record_hash in
		previous_state_sha256=*)
			state_previous_record_hash=${state_previous_record_hash#previous_state_sha256=}
			;;
		*) die 'trust state previous state hash is invalid' ;;
	esac
	validate_hash_or_none "$state_previous_record_hash" \
		'trust state previous state hash'
	case $state_root in
		root_id=*) state_root=${state_root#root_id=} ;;
		*) die 'trust state root ID is invalid' ;;
	esac
	validate_identifier "$state_root" 'trust state root ID'
	case $state_signature_hash in
		signature_sha256=*)
			state_signature_hash=${state_signature_hash#signature_sha256=}
			;;
		*) die 'trust state signature hash is invalid' ;;
	esac
	validate_hash "$state_signature_hash" 'trust state signature hash'
	case $state_roots_hash in
		roots_sha256=*) state_roots_hash=${state_roots_hash#roots_sha256=} ;;
		*) die 'trust state release roots hash is invalid' ;;
	esac
	validate_hash "$state_roots_hash" 'trust state release roots hash'
	[ -z "$state_extra" ] || die 'trust state has extra fields'
	{
		printf '%s\n' \
			'schema=HostImageReleaseTrustState/v1' \
			"sequence=$state_sequence" \
			"trust_sha256=$state_hash" \
			"previous_hash=$state_previous" \
			"previous_state_sha256=$state_previous_record_hash" \
			"root_id=$state_root" \
			"signature_sha256=$state_signature_hash" \
			"roots_sha256=$state_roots_hash"
	} > "$work_dir/state.canonical"
	cmp -s "$state_file" "$work_dir/state.canonical" ||
		die 'trust state is not canonical'
	state_record_hash=$(sha256_file "$state_file" 'trust state')
}

scan_state() {
	state_dir=$1
	high_water_file=$2
	validate_owned_directory "$state_dir" 'trust state directory'
	parse_high_water "$high_water_file"

	current_state_sequence=0
	current_state_hash=none
	current_state_root=
	current_state_signature_hash=
	current_state_roots_hash=
	current_state_previous_hash=none
	current_state_record_hash=none
	state_entries=0
	state_expected_sequence=1
	state_expected_previous=none
	state_expected_previous_record_hash=none
	high_water_state_roots_hash=
	high_water_seen=false
	[ "$high_water_sequence" -ne 0 ] || high_water_seen=true
	for state_hidden in "$state_dir"/.[!.]* "$state_dir"/..?*; do
		if [ -e "$state_hidden" ] || [ -L "$state_hidden" ]; then
			die 'trust state directory contains an invalid hidden entry'
		fi
	done
	for state_candidate in "$state_dir"/*; do
		if [ "$state_candidate" = "$state_dir/*" ] &&
			[ ! -e "$state_candidate" ]; then
			break
		fi
		[ -f "$state_candidate" ] && [ ! -L "$state_candidate" ] ||
			die 'trust state directory contains an invalid entry'
		parse_state_file "$state_candidate"
		state_name=${state_candidate##*/}
		expected_state_name=$(printf '%020d.state' "$state_sequence") ||
			die 'cannot format trust state name'
		[ "$state_name" = "$expected_state_name" ] ||
			die 'trust state filename is invalid'
		[ "$state_sequence" -eq "$state_expected_sequence" ] ||
			die 'trust state history has a gap'
		[ "$state_previous" = "$state_expected_previous" ] ||
			die 'trust state history is forked'
		[ "$state_previous_record_hash" = \
			"$state_expected_previous_record_hash" ] ||
			die 'trust state record history is forked'
		if [ "$state_sequence" -eq "$high_water_sequence" ]; then
			[ "$state_hash" = "$high_water_hash" ] ||
				die 'durable trust high-water hash does not match trust state history'
			[ "$state_record_hash" = "$high_water_state_hash" ] ||
				die 'durable trust high-water state hash does not match trust state history'
			high_water_state_roots_hash=$state_roots_hash
			high_water_seen=true
		fi
		state_entries=$((state_entries + 1))
		current_state_sequence=$state_sequence
		current_state_hash=$state_hash
		current_state_root=$state_root
		current_state_signature_hash=$state_signature_hash
		current_state_roots_hash=$state_roots_hash
		current_state_previous_hash=$state_previous
		current_state_record_hash=$state_record_hash
		state_expected_previous=$state_hash
		state_expected_previous_record_hash=$state_record_hash
		state_expected_sequence=$((state_expected_sequence + 1))
	done
	[ "$state_entries" -eq "$current_state_sequence" ] ||
		die 'trust state history has a gap'
	[ "$current_state_sequence" -ge "$high_water_sequence" ] ||
		die 'trust state history is truncated below durable high-water'
	[ "$high_water_seen" = true ] ||
		die 'durable trust high-water generation is absent from trust state history'
}

validate_roots_file() {
	roots_input=$1
	roots_trust_prefix=$2
	validate_anchor_file "$roots_input" 'release-root allowed signers'
	stable_snapshot "$roots_input" 'release-root allowed signers'
	roots_input=$snapshot_path
	validated_roots_path=$roots_input

	roots_ids=$work_dir/validated-roots.ids
	roots_keys=$work_dir/validated-roots.keys
	roots_canonical=$work_dir/validated-roots.canonical
	: > "$roots_ids"
	: > "$roots_keys"
	: > "$roots_canonical"
	while IFS= read -r roots_line || [ -n "$roots_line" ]; do
		roots_id=
		roots_options=
		roots_type=
		roots_blob=
		roots_extra=
		IFS=' ' read -r roots_id roots_options roots_type roots_blob \
			roots_extra <<-EOF
		$roots_line
		EOF
		[ -z "$roots_extra" ] ||
			die 'release-root allowed signers line has extra fields'
		validate_identifier "$roots_id" 'release root ID'
		[ "$roots_options" = "namespaces=\"$trust_namespace\"" ] ||
			die 'release root namespace is invalid'
		case $roots_type in
			ssh-*|ecdsa-*|sk-*) ;;
			*) die 'release root key type is unsupported' ;;
		esac
		case $roots_blob in
			''|*[!A-Za-z0-9+/=]*) die 'release root key body is invalid' ;;
		esac
		printf '%s %s\n' "$roots_type" "$roots_blob" \
			> "$work_dir/root-key-check"
		ssh-keygen -l -f "$work_dir/root-key-check" >/dev/null 2>&1 ||
			die 'release root key is invalid'
		printf '%s\n' "$roots_id" >> "$roots_ids"
		printf '%s|%s\n' "$roots_type" "$roots_blob" >> "$roots_keys"
		printf '%s namespaces="%s" %s %s\n' \
			"$roots_id" "$trust_namespace" "$roots_type" "$roots_blob" \
			>> "$roots_canonical"
	done < "$roots_input"

	sort -u "$roots_ids" > "$work_dir/validated-roots.ids.sorted"
	sort -u "$roots_keys" > "$work_dir/validated-roots.keys.sorted"
	[ "$(wc -l < "$roots_ids")" -eq \
		"$(wc -l < "$work_dir/validated-roots.ids.sorted")" ] ||
		die 'release-root allowed signers repeats a root ID'
	[ "$(wc -l < "$roots_keys")" -eq \
		"$(wc -l < "$work_dir/validated-roots.keys.sorted")" ] ||
		die 'release roots must use distinct public keys'
	cmp -s "$work_dir/validated-roots.ids.sorted" \
		"$work_dir/$roots_trust_prefix.roots" ||
		die 'release-root allowed signers does not match trust root IDs'
	sort "$roots_canonical" > "$work_dir/validated-roots.canonical.sorted"
	cmp -s "$roots_input" "$work_dir/validated-roots.canonical.sorted" ||
		die 'release-root allowed signers is not canonical'

	while IFS= read -r roots_release_key ||
		[ -n "$roots_release_key" ]; do
		split_key_line "$roots_release_key"
		if grep -Fqx "$key_type|$key_blob" \
			"$work_dir/validated-roots.keys"; then
			die "release root is reused as release signer: $key_id"
		fi
	done < "$work_dir/$roots_trust_prefix.keys"
}

ensure_trust_current() {
	trust_file=$1
	state_dir=$2
	trust_signature_file=$3
	roots_file=$4
	high_water_file=$5
	parse_trust "$trust_file" current
	current_trust_file=$(trust_path_of current)
	current_trust_sequence=$(trust_sequence_of current)
	current_trust_previous=$(trust_previous_of current)
	current_trust_hash=$(sha256_file "$current_trust_file" 'trust bundle')
	scan_state "$state_dir" "$high_water_file"
	[ "$current_state_sequence" -gt 0 ] ||
		die 'no trust generation has been accepted'
	[ "$current_state_sequence" -eq "$high_water_sequence" ] ||
		die 'trust state advances beyond durable high-water'
	[ "$current_trust_sequence" -eq "$current_state_sequence" ] ||
		die 'trust bundle is stale'
	[ "$current_trust_hash" = "$current_state_hash" ] ||
		die 'trust bundle is forked'
	[ "$current_trust_previous" = "$current_state_previous_hash" ] ||
		die 'trust bundle previous hash does not match accepted trust state'
	stable_snapshot "$trust_signature_file" 'trust signature'
	current_trust_signature_file=$snapshot_path
	validate_roots_file "$roots_file" current
	current_roots_hash=$(sha256_file "$validated_roots_path" \
		'release-root allowed signers')
	[ "$current_roots_hash" = "$current_state_roots_hash" ] ||
		die 'release roots do not match accepted trust state'
	grep -Fqx "$current_state_root" "$work_dir/current.roots" ||
		die 'accepted trust root ID is not declared by bundle'
	[ "$(sha256_file "$current_trust_signature_file" 'trust signature')" = \
		"$current_state_signature_hash" ] ||
		die 'trust signature does not match accepted state'
	verify_signature "$current_trust_file" "$current_trust_signature_file" \
		"$validated_roots_path" \
		"$current_state_root" "$trust_namespace" 'trust bundle'
}

validate_transition() {
	old_sequence=$(trust_sequence_of old)
	new_sequence=$(trust_sequence_of new)
	[ "$new_sequence" -eq $((old_sequence + 1)) ] ||
		die 'trust sequence must advance by one'
	cmp -s "$work_dir/old.roots" "$work_dir/new.roots" ||
		die 'release root IDs changed outside recovery-kit authorization'

	while IFS= read -r old_key_line || [ -n "$old_key_line" ]; do
		split_key_line "$old_key_line"
		old_id=$key_id
		old_type=$key_type
		old_blob=$key_blob
		old_namespace=$key_namespace
		old_first=$key_first
		old_retire=$key_retire
		old_state=$key_state
		new_key_line=$(trust_key_line new "$old_id") ||
			die "release key disappeared from trust: $old_id"
		split_key_line "$new_key_line"
		[ "$key_type" = "$old_type" ] &&
			[ "$key_blob" = "$old_blob" ] &&
			[ "$key_namespace" = "$old_namespace" ] &&
			[ "$key_first" = "$old_first" ] ||
			die "release key identity changed: $old_id"
		case "$old_state:$key_state" in
			active:active)
				[ "$key_retire" -eq 0 ] ||
					die "active release key retirement changed: $old_id"
				;;
			active:retiring)
				[ "$key_retire" -eq "$new_sequence" ] ||
					die "release key retirement must start at the new generation: $old_id"
				;;
			active:revoked) ;;
			retiring:retiring)
				[ "$key_retire" -eq "$old_retire" ] ||
					die "release key retirement changed: $old_id"
				;;
			retiring:revoked|revoked:revoked) ;;
			*) die "release key state transition is invalid: $old_id" ;;
		esac
	done < "$work_dir/old.keys"

	while IFS= read -r new_key_line || [ -n "$new_key_line" ]; do
		split_key_line "$new_key_line"
		if ! trust_key_line old "$key_id" >/dev/null 2>&1; then
			[ "$key_state" = active ] &&
				[ "$key_first" -eq "$new_sequence" ] &&
				[ "$key_retire" -eq 0 ] ||
				die "new release key must become active in the new generation: $key_id"
		fi
	done < "$work_dir/new.keys"
}

generate_allowed_signers() {
	trust_prefix=$1
	allowed_output=$2
	: > "$allowed_output"
	while IFS= read -r allowed_key_line || [ -n "$allowed_key_line" ]; do
		split_key_line "$allowed_key_line"
		case $key_state in
			active|retiring)
				printf '%s namespaces="%s" %s %s\n' \
					"$key_id" "$release_namespace" "$key_type" "$key_blob" \
					>> "$allowed_output"
				;;
			revoked) ;;
		esac
	done < "$work_dir/$trust_prefix.keys"
}

parse_release() {
	release_file=$1
	stable_snapshot "$release_file" 'HostImage release'
	release_file=$snapshot_path
	parsed_release_file=$release_file

	release_schema=
	release_key_id=
	release_generation=
	release_lock_hash=
	release_bundle_hash=
	release_manifest_hash=
	release_image_hash=
	release_extra=
	{
		IFS= read -r release_schema || :
		IFS= read -r release_key_id || :
		IFS= read -r release_generation || :
		IFS= read -r release_lock_hash || :
		IFS= read -r release_bundle_hash || :
		IFS= read -r release_manifest_hash || :
		IFS= read -r release_image_hash || :
		IFS= read -r release_extra || :
	} < "$release_file"
	[ "$release_schema" = 'schema=HostImageRelease/v1' ] ||
		die 'HostImage release schema is invalid'
	case $release_key_id in
		key_id=*) release_key_id=${release_key_id#key_id=} ;;
		*) die 'HostImage release key ID is invalid' ;;
	esac
	validate_identifier "$release_key_id" 'HostImage release key ID'
	case $release_generation in
		trust_generation=*)
			release_generation=${release_generation#trust_generation=}
			;;
		*) die 'HostImage release trust generation is invalid' ;;
	esac
	validate_positive_uint "$release_generation" \
		'HostImage release trust generation'
	case $release_lock_hash in
		inputs_lock_sha256=*)
			release_lock_hash=${release_lock_hash#inputs_lock_sha256=}
			;;
		*) die 'HostImage release lock hash is invalid' ;;
	esac
	validate_hash "$release_lock_hash" 'HostImage release lock hash'
	case $release_bundle_hash in
		inputs_bundle_sha256=*)
			release_bundle_hash=${release_bundle_hash#inputs_bundle_sha256=}
			;;
		*) die 'HostImage release inputs bundle hash is invalid' ;;
	esac
	validate_hash "$release_bundle_hash" \
		'HostImage release inputs bundle hash'
	case $release_manifest_hash in
		manifest_sha256=*)
			release_manifest_hash=${release_manifest_hash#manifest_sha256=}
			;;
		*) die 'HostImage release manifest hash is invalid' ;;
	esac
	validate_hash "$release_manifest_hash" 'HostImage release manifest hash'
	case $release_image_hash in
		image_sha256=*)
			release_image_hash=${release_image_hash#image_sha256=}
			;;
		*) die 'HostImage release image hash is invalid' ;;
	esac
	validate_hash "$release_image_hash" 'HostImage release image hash'
	[ -z "$release_extra" ] || die 'HostImage release has extra fields'

	{
		printf '%s\n' \
			'schema=HostImageRelease/v1' \
			"key_id=$release_key_id" \
			"trust_generation=$release_generation" \
			"inputs_lock_sha256=$release_lock_hash" \
			"inputs_bundle_sha256=$release_bundle_hash" \
			"manifest_sha256=$release_manifest_hash" \
			"image_sha256=$release_image_hash"
	} > "$work_dir/release.canonical"
	cmp -s "$release_file" "$work_dir/release.canonical" ||
		die 'HostImage release is not canonical'
}

validate_release_key() {
	trust_prefix=$1
	release_mode=$2
	release_key_line=$(trust_key_line "$trust_prefix" "$release_key_id") ||
		die 'HostImage release signer is unknown'
	split_key_line "$release_key_line"
	[ "$release_generation" -ge "$key_first" ] ||
		die 'HostImage release predates its signer'
	# Retirement represents confirmed key loss, not compromise. This format has
	# no trusted signing time, so a declared release generation cannot prove
	# when a signature was made. A retiring key may verify only its historical
	# generation and may never sign here; suspected compromise must revoke the
	# key and quarantine every release it signed.
	case $key_state in
		active)
			[ "$release_generation" -le "$current_state_sequence" ] ||
				die 'HostImage release uses a future trust generation'
			if [ "$release_mode" = signing ]; then
				[ "$release_generation" -eq "$current_state_sequence" ] ||
					die 'new HostImage release must use current trust generation'
			fi
			;;
		retiring)
			[ "$release_mode" = verification ] ||
				die 'retiring HostImage release signer cannot sign new releases'
			[ "$release_generation" -lt "$key_retire" ] ||
				die 'HostImage release was signed after signer retirement'
			;;
		revoked)
			die 'HostImage release signer is revoked'
			;;
		*) die 'HostImage release signer state is invalid' ;;
	esac
}

verify_release_artifacts() {
	actual_lock_hash=$(stable_sha256 "$lock_file" 'inputs lock') ||
		die 'cannot verify inputs lock'
	[ "$actual_lock_hash" = "$release_lock_hash" ] ||
		die 'inputs lock does not match HostImage release'
	actual_bundle_hash=$(stable_sha256 "$inputs_bundle_file" \
		'inputs bundle') ||
		die 'cannot verify inputs bundle'
	[ "$actual_bundle_hash" = "$release_bundle_hash" ] ||
		die 'inputs bundle does not match HostImage release'
	actual_manifest_hash=$(stable_sha256 "$manifest_file" \
		'image manifest') ||
		die 'cannot verify image manifest'
	[ "$actual_manifest_hash" = "$release_manifest_hash" ] ||
		die 'image manifest does not match HostImage release'
	actual_image_hash=$(stable_sha256 "$image_file" \
		'HostImage artifact') ||
		die 'cannot verify HostImage artifact'
	[ "$actual_image_hash" = "$release_image_hash" ] ||
		die 'HostImage artifact does not match HostImage release'
}

sign_payload() {
	payload_file=$1
	identity_file=$2
	namespace=$3
	signature_prepared=$4

	cp -- "$payload_file" "$work_dir/payload" ||
		die 'cannot stage signing payload'
	rm -f -- "$work_dir/payload.sig"
	if ! ssh-keygen -Y sign -f "$identity_file" -n "$namespace" \
		"$work_dir/payload" > "$work_dir/sign.stdout" \
		2> "$work_dir/sign.stderr"; then
		die 'offline signature failed'
	fi
	[ -f "$work_dir/payload.sig" ] && [ ! -L "$work_dir/payload.sig" ] ||
		die 'offline signature was not produced'
	cp -- "$work_dir/payload.sig" "$signature_prepared" ||
		die 'cannot stage offline signature'
}

verify_signature() {
	verify_payload_file=$1
	verify_signature_file=$2
	verify_allowed_file=$3
	verify_principal=$4
	verify_namespace=$5
	verify_label=$6

	if ! ssh-keygen -Y verify -f "$verify_allowed_file" \
		-I "$verify_principal" -n "$verify_namespace" \
		-s "$verify_signature_file" \
		< "$verify_payload_file" > "$work_dir/verify.stdout" \
		2> "$work_dir/verify.stderr"; then
		die "$verify_label signature is invalid"
	fi
}

command_trust_create() {
	output_file=
	sequence=
	previous_hash=
	root_lines=$work_dir/create.roots
	key_lines=$work_dir/create.keys
	: > "$root_lines"
	: > "$key_lines"

	while [ "$#" -gt 0 ]; do
		case $1 in
			--output)
				[ "$#" -ge 2 ] || usage_error
				output_file=$2
				shift 2
				;;
			--sequence)
				[ "$#" -ge 2 ] || usage_error
				sequence=$2
				shift 2
				;;
			--previous-hash)
				[ "$#" -ge 2 ] || usage_error
				previous_hash=$2
				shift 2
				;;
			--root)
				[ "$#" -ge 2 ] || usage_error
				validate_identifier "$2" 'trust root ID'
				printf '%s\n' "$2" >> "$root_lines"
				shift 2
				;;
			--release-key)
				[ "$#" -ge 6 ] || usage_error
				create_key_id=$2
				create_public_file=$3
				create_first=$4
				create_retire=$5
				create_state=$6
				validate_identifier "$create_key_id" 'release key ID'
				validate_positive_uint "$create_first" \
					'release key first generation'
				validate_uint "$create_retire" \
					'release key retirement generation'
				case $create_state in
					active|retiring|revoked) ;;
					*) die 'release key state is invalid' ;;
				esac
				read_public_key "$create_public_file"
				create_key_type=$public_type
				create_key_blob=$public_blob
				printf '%s|%s|%s|%s|%s|%s|%s\n' \
					"$create_key_id" "$create_key_type" "$create_key_blob" \
					"$release_namespace" "$create_first" "$create_retire" \
					"$create_state" >> "$key_lines"
				shift 6
				;;
			*) usage_error ;;
		esac
	done

	[ -n "$output_file" ] && [ -n "$sequence" ] &&
		[ -n "$previous_hash" ] || usage_error
	validate_positive_uint "$sequence" 'trust sequence'
	validate_hash_or_none "$previous_hash" 'trust previous hash'
	sort -u "$root_lines" > "$work_dir/create.roots.sorted"
	sort -u "$key_lines" > "$work_dir/create.keys.sorted"
	[ "$(wc -l < "$root_lines")" -eq \
		"$(wc -l < "$work_dir/create.roots.sorted")" ] ||
		die 'trust bundle repeats a root ID'
	cut -d '|' -f 1 "$key_lines" |
		sort -u > "$work_dir/create.key-ids"
	[ "$(wc -l < "$key_lines")" -eq \
		"$(wc -l < "$work_dir/create.key-ids")" ] ||
		die 'trust bundle repeats a release key ID'
	{
		printf '%s\n' \
			'schema=HostImageReleaseTrust/v1' \
			"sequence=$sequence" \
			"previous_hash=$previous_hash"
		sed 's/^/root=/' "$work_dir/create.roots.sorted"
		sed 's/^/release_key=/' "$work_dir/create.keys.sorted"
	} > "$work_dir/trust.new"
	parse_trust "$work_dir/trust.new" created
	publish_file "$work_dir/trust.new" "$output_file" 'trust bundle'
	log "created HostImage release trust generation $sequence"
}

command_trust_sign() {
	bundle_file=
	roots_file=
	identity_file=
	root_id=
	signature_file=
	while [ "$#" -gt 0 ]; do
		case $1 in
			--bundle) [ "$#" -ge 2 ] || usage_error; bundle_file=$2; shift 2 ;;
			--roots) [ "$#" -ge 2 ] || usage_error; roots_file=$2; shift 2 ;;
			--identity) [ "$#" -ge 2 ] || usage_error; identity_file=$2; shift 2 ;;
			--root-id) [ "$#" -ge 2 ] || usage_error; root_id=$2; shift 2 ;;
			--signature) [ "$#" -ge 2 ] || usage_error; signature_file=$2; shift 2 ;;
			*) usage_error ;;
		esac
	done
	[ -n "$bundle_file" ] && [ -n "$roots_file" ] &&
		[ -n "$identity_file" ] &&
		[ -n "$root_id" ] && [ -n "$signature_file" ] || usage_error
	parse_trust "$bundle_file" signing
	signing_bundle_file=$(trust_path_of signing)
	validate_roots_file "$roots_file" signing
	validate_identifier "$root_id" 'trust root ID'
	grep -Fqx "$root_id" "$work_dir/signing.roots" ||
		die 'signing root ID is not declared by trust bundle'
	validate_private_identity "$identity_file"
	ssh-keygen -y -f "$identity_file" > "$work_dir/root-identity.pub" \
		2>/dev/null ||
		die 'cannot derive release-root signing identity public key'
	read_public_key "$work_dir/root-identity.pub"
	identity_type=$public_type
	identity_blob=$public_blob
	expected_root_type=
	expected_root_blob=
	expected_root_count=0
	while IFS=' ' read -r candidate_root_id _candidate_root_options \
		candidate_root_type candidate_root_blob candidate_root_extra
	do
		[ -z "$candidate_root_extra" ] ||
			die 'release-root allowed signers parse failed'
		if [ "$candidate_root_id" = "$root_id" ]; then
			expected_root_type=$candidate_root_type
			expected_root_blob=$candidate_root_blob
			expected_root_count=$((expected_root_count + 1))
		fi
	done < "$validated_roots_path"
	[ "$expected_root_count" -eq 1 ] ||
		die 'release root ID is unavailable'
	[ "$identity_type" = "$expected_root_type" ] &&
		[ "$identity_blob" = "$expected_root_blob" ] ||
		die 'signing identity does not match release root ID'
	validate_output_path "$signature_file" 'trust signature'
	sign_payload "$signing_bundle_file" "$identity_file" "$trust_namespace" \
		"$work_dir/trust.sig"
	publish_file "$work_dir/trust.sig" "$signature_file" 'trust signature'
	log "signed HostImage release trust as $root_id"
}

command_trust_accept() {
	bundle_file=
	signature_file=
	roots_file=
	root_id=
	state_dir=
	high_water_file=
	next_high_water_file=
	allowed_file=
	previous_bundle=
	bootstrap=false
	while [ "$#" -gt 0 ]; do
		case $1 in
			--bundle) [ "$#" -ge 2 ] || usage_error; bundle_file=$2; shift 2 ;;
			--signature) [ "$#" -ge 2 ] || usage_error; signature_file=$2; shift 2 ;;
			--roots) [ "$#" -ge 2 ] || usage_error; roots_file=$2; shift 2 ;;
			--root-id) [ "$#" -ge 2 ] || usage_error; root_id=$2; shift 2 ;;
			--state-dir) [ "$#" -ge 2 ] || usage_error; state_dir=$2; shift 2 ;;
			--high-water)
				[ "$#" -ge 2 ] || usage_error
				high_water_file=$2
				shift 2
				;;
			--next-high-water)
				[ "$#" -ge 2 ] || usage_error
				next_high_water_file=$2
				shift 2
				;;
			--allowed-signers) [ "$#" -ge 2 ] || usage_error; allowed_file=$2; shift 2 ;;
			--previous-bundle)
				[ "$#" -ge 2 ] || usage_error
				previous_bundle=$2
				shift 2
				;;
			--bootstrap)
				bootstrap=true
				shift
				;;
			*) usage_error ;;
		esac
	done
	[ -n "$bundle_file" ] && [ -n "$signature_file" ] &&
		[ -n "$roots_file" ] && [ -n "$root_id" ] &&
		[ -n "$state_dir" ] && [ -n "$high_water_file" ] &&
		[ -n "$next_high_water_file" ] &&
		[ -n "$allowed_file" ] || usage_error
	case $allowed_file in
		"$state_dir"|"$state_dir"/*)
			die 'release allowed signers must be outside trust state directory'
			;;
	esac
	case $high_water_file in
		"$state_dir"|"$state_dir"/*)
			die 'durable trust high-water must be outside trust state directory'
			;;
	esac
	case $next_high_water_file in
		"$state_dir"|"$state_dir"/*)
			die 'next trust high-water must be outside trust state directory'
			;;
	esac
	[ "$next_high_water_file" != "$high_water_file" ] ||
		die 'next trust high-water must not overwrite durable high-water'
	[ "$allowed_file" != "$high_water_file" ] &&
		[ "$allowed_file" != "$next_high_water_file" ] ||
		die 'trust high-water and release allowed signers paths must be distinct'
	parse_trust "$bundle_file" new
	new_bundle_file=$(trust_path_of new)
	stable_snapshot "$signature_file" 'trust signature'
	new_signature_file=$snapshot_path
	validate_roots_file "$roots_file" new
	new_roots_hash=$(sha256_file "$validated_roots_path" \
		'release-root allowed signers')
	validate_identifier "$root_id" 'trust root ID'
	grep -Fqx "$root_id" "$work_dir/new.roots" ||
		die 'trust signer root ID is not declared by bundle'
	verify_signature "$new_bundle_file" "$new_signature_file" \
		"$validated_roots_path" \
		"$root_id" "$trust_namespace" 'trust bundle'
	scan_state "$state_dir" "$high_water_file"
	new_sequence=$(trust_sequence_of new)
	new_previous=$(trust_previous_of new)
	new_hash=$(sha256_file "$new_bundle_file" 'trust bundle')
	new_signature_hash=$(sha256_file "$new_signature_file" 'trust signature')

	if [ "$new_sequence" -le "$high_water_sequence" ]; then
		die 'trust bundle is stale'
	fi
	[ "$new_sequence" -eq $((high_water_sequence + 1)) ] ||
		die 'trust bundle sequence has a gap'
	[ "$new_previous" = "$high_water_hash" ] ||
		die 'trust bundle previous hash is unknown'
	if [ "$current_state_sequence" -ne "$high_water_sequence" ] &&
		[ "$current_state_sequence" -ne "$new_sequence" ]; then
		die 'trust state advances beyond recoverable trust generation'
	fi

	if [ "$high_water_sequence" -eq 0 ]; then
		[ "$bootstrap" = true ] ||
			die 'initial trust acceptance requires an explicit bootstrap ceremony'
		[ "$new_sequence" -eq 1 ] && [ "$new_previous" = none ] ||
			die 'first accepted trust bundle must be generation 1'
		[ -z "$previous_bundle" ] ||
			die 'generation 1 must not have a previous bundle'
		while IFS= read -r genesis_key || [ -n "$genesis_key" ]; do
			split_key_line "$genesis_key"
			[ "$key_state" = active ] && [ "$key_first" -eq 1 ] ||
			die 'generation 1 release keys must be active from generation 1'
		done < "$work_dir/new.keys"
	else
		[ "$bootstrap" != true ] ||
			die 'bootstrap is only valid for an empty trust state'
		[ "$new_roots_hash" = "$high_water_state_roots_hash" ] ||
			die 'release roots changed without a re-bootstrap ceremony'
		[ -n "$previous_bundle" ] ||
			die 'previous trust bundle is required'
		parse_trust "$previous_bundle" old
		old_bundle_file=$(trust_path_of old)
		old_hash=$(sha256_file "$old_bundle_file" 'previous trust bundle')
		old_sequence=$(trust_sequence_of old)
		[ "$old_sequence" -eq "$high_water_sequence" ] &&
			[ "$old_hash" = "$high_water_hash" ] ||
			die 'previous trust bundle is not the accepted generation'
		validate_transition
	fi

	generate_allowed_signers new "$work_dir/allowed-signers"
	state_name=$(printf '%020d.state' "$new_sequence") ||
		die 'cannot format trust state name'
	state_target=$state_dir/$state_name
	{
		printf '%s\n' \
			'schema=HostImageReleaseTrustState/v1' \
			"sequence=$new_sequence" \
			"trust_sha256=$new_hash" \
			"previous_hash=$new_previous" \
			"previous_state_sha256=$high_water_state_hash" \
			"root_id=$root_id" \
			"signature_sha256=$new_signature_hash" \
			"roots_sha256=$new_roots_hash"
	} > "$work_dir/state.new"
	new_state_hash=$(sha256_file "$work_dir/state.new" 'new trust state')
	if [ "$current_state_sequence" -eq "$new_sequence" ]; then
		[ "$current_state_record_hash" = "$new_state_hash" ] ||
			die 'committed trust state differs from retry candidate'
	fi
	{
		printf '%s\n' \
			'schema=HostImageReleaseTrustHighWater/v1' \
			"sequence=$new_sequence" \
			"trust_sha256=$new_hash" \
			"state_sha256=$new_state_hash"
	} > "$work_dir/high-water.next"
	publish_file_or_match "$work_dir/allowed-signers" "$allowed_file" \
		'release allowed signers output' regular
	# This file is only a proposal until the command commits state and exits
	# successfully. The recovery kit promotes it out of band after that result.
	publish_file_or_match "$work_dir/high-water.next" "$next_high_water_file" \
		'next trust high-water' anchor
	publish_file_or_match "$work_dir/state.new" "$state_target" \
		'trust state' regular
	log "accepted HostImage release trust generation $new_sequence"
	log 'promote the next trust high-water with the recovery kit only after this success'
}

command_release_create() {
	output_file=
	lock_file=
	inputs_bundle_file=
	manifest_file=
	image_file=
	release_key_id=
	trust_file=
	trust_signature_file=
	roots_file=
	state_dir=
	high_water_file=
	while [ "$#" -gt 0 ]; do
		case $1 in
			--output) [ "$#" -ge 2 ] || usage_error; output_file=$2; shift 2 ;;
			--lock) [ "$#" -ge 2 ] || usage_error; lock_file=$2; shift 2 ;;
			--inputs-bundle) [ "$#" -ge 2 ] || usage_error; inputs_bundle_file=$2; shift 2 ;;
			--manifest) [ "$#" -ge 2 ] || usage_error; manifest_file=$2; shift 2 ;;
			--image) [ "$#" -ge 2 ] || usage_error; image_file=$2; shift 2 ;;
			--key-id) [ "$#" -ge 2 ] || usage_error; release_key_id=$2; shift 2 ;;
			--trust) [ "$#" -ge 2 ] || usage_error; trust_file=$2; shift 2 ;;
			--trust-signature)
				[ "$#" -ge 2 ] || usage_error
				trust_signature_file=$2
				shift 2
				;;
			--roots) [ "$#" -ge 2 ] || usage_error; roots_file=$2; shift 2 ;;
			--state-dir) [ "$#" -ge 2 ] || usage_error; state_dir=$2; shift 2 ;;
			--high-water)
				[ "$#" -ge 2 ] || usage_error
				high_water_file=$2
				shift 2
				;;
			*) usage_error ;;
		esac
	done
	[ -n "$output_file" ] && [ -n "$lock_file" ] &&
		[ -n "$inputs_bundle_file" ] && [ -n "$manifest_file" ] &&
		[ -n "$image_file" ] && [ -n "$release_key_id" ] &&
		[ -n "$trust_file" ] && [ -n "$trust_signature_file" ] &&
		[ -n "$roots_file" ] && [ -n "$state_dir" ] &&
		[ -n "$high_water_file" ] || usage_error
	validate_identifier "$release_key_id" 'HostImage release key ID'
	ensure_trust_current "$trust_file" "$state_dir" \
		"$trust_signature_file" "$roots_file" "$high_water_file"
	release_generation=$current_state_sequence
	validate_release_key current signing
	release_lock_digest=$(stable_sha256 "$lock_file" 'inputs lock') ||
		die 'cannot bind inputs lock'
	release_bundle_digest=$(stable_sha256 "$inputs_bundle_file" \
		'inputs bundle') ||
		die 'cannot bind inputs bundle'
	release_manifest_digest=$(stable_sha256 "$manifest_file" \
		'image manifest') ||
		die 'cannot bind image manifest'
	release_image_digest=$(stable_sha256 "$image_file" \
		'HostImage artifact') ||
		die 'cannot bind HostImage artifact'
	{
		printf '%s\n' \
			'schema=HostImageRelease/v1' \
			"key_id=$release_key_id" \
			"trust_generation=$release_generation" \
			"inputs_lock_sha256=$release_lock_digest" \
			"inputs_bundle_sha256=$release_bundle_digest" \
			"manifest_sha256=$release_manifest_digest" \
			"image_sha256=$release_image_digest"
	} > "$work_dir/release.new"
	parse_release "$work_dir/release.new"
	publish_file "$work_dir/release.new" "$output_file" 'HostImage release'
	log "created HostImage release for signer $release_key_id"
}

command_release_sign() {
	release_file=
	trust_file=
	trust_signature_file=
	roots_file=
	state_dir=
	high_water_file=
	identity_file=
	signature_file=
	hash_file=
	while [ "$#" -gt 0 ]; do
		case $1 in
			--release) [ "$#" -ge 2 ] || usage_error; release_file=$2; shift 2 ;;
			--trust) [ "$#" -ge 2 ] || usage_error; trust_file=$2; shift 2 ;;
			--trust-signature)
				[ "$#" -ge 2 ] || usage_error
				trust_signature_file=$2
				shift 2
				;;
			--roots) [ "$#" -ge 2 ] || usage_error; roots_file=$2; shift 2 ;;
			--state-dir) [ "$#" -ge 2 ] || usage_error; state_dir=$2; shift 2 ;;
			--high-water)
				[ "$#" -ge 2 ] || usage_error
				high_water_file=$2
				shift 2
				;;
			--identity) [ "$#" -ge 2 ] || usage_error; identity_file=$2; shift 2 ;;
			--signature) [ "$#" -ge 2 ] || usage_error; signature_file=$2; shift 2 ;;
			--hash) [ "$#" -ge 2 ] || usage_error; hash_file=$2; shift 2 ;;
			*) usage_error ;;
		esac
	done
	[ -n "$release_file" ] && [ -n "$trust_file" ] &&
		[ -n "$trust_signature_file" ] && [ -n "$roots_file" ] &&
		[ -n "$state_dir" ] && [ -n "$high_water_file" ] &&
		[ -n "$identity_file" ] &&
		[ -n "$signature_file" ] && [ -n "$hash_file" ] || usage_error
	[ "$signature_file" != "$hash_file" ] ||
		die 'HostImage release signature and hash paths must be different'
	parse_release "$release_file"
	ensure_trust_current "$trust_file" "$state_dir" \
		"$trust_signature_file" "$roots_file" "$high_water_file"
	validate_release_key current signing
	validate_private_identity "$identity_file"
	signature_exists=false
	hash_exists=false
	if [ -e "$signature_file" ] || [ -L "$signature_file" ]; then
		stable_snapshot "$signature_file" 'HostImage release signature'
		existing_signature_file=$snapshot_path
		signature_exists=true
	else
		validate_output_path "$signature_file" 'HostImage release signature'
	fi
	if [ -e "$hash_file" ] || [ -L "$hash_file" ]; then
		stable_snapshot "$hash_file" 'HostImage release hash'
		existing_hash_file=$snapshot_path
		hash_exists=true
	else
		validate_output_path "$hash_file" 'HostImage release hash'
	fi
	ssh-keygen -y -f "$identity_file" > "$work_dir/identity.pub" 2>/dev/null ||
		die 'cannot derive signing identity public key'
	read_public_key "$work_dir/identity.pub"
	identity_type=$public_type
	identity_blob=$public_blob
	[ "$identity_type" = "$key_type" ] &&
		[ "$identity_blob" = "$key_blob" ] ||
		die 'signing identity does not match HostImage release key ID'
	if [ "$signature_exists" = true ]; then
		cp -- "$existing_signature_file" "$work_dir/release.sig" ||
			die 'cannot stage existing HostImage release signature'
	else
		sign_payload "$parsed_release_file" "$identity_file" \
			"$release_namespace" \
			"$work_dir/release.sig"
	fi
	release_hash=$(sha256_file "$parsed_release_file" 'HostImage release')
	{
		printf '%s\n' \
			'schema=HostImageReleaseHash/v1' \
			"sha256=$release_hash"
	} > "$work_dir/release.hash"
	printf '%s namespaces="%s" %s %s\n' \
		"$release_key_id" "$release_namespace" "$key_type" "$key_blob" \
		> "$work_dir/release-allowed"
	verify_signature "$parsed_release_file" "$work_dir/release.sig" \
		"$work_dir/release-allowed" "$release_key_id" \
		"$release_namespace" 'HostImage release'
	if [ "$hash_exists" = true ]; then
		cmp -s "$existing_hash_file" "$work_dir/release.hash" ||
			die 'existing HostImage release hash has different content'
	else
		publish_file "$work_dir/release.hash" "$hash_file" \
			'HostImage release hash'
	fi
	if [ "$signature_exists" != true ]; then
		publish_file "$work_dir/release.sig" "$signature_file" \
			'HostImage release signature'
	fi
	log "signed HostImage release as $release_key_id"
}

command_release_verify() {
	release_file=
	signature_file=
	hash_file=
	trust_file=
	trust_signature_file=
	roots_file=
	state_dir=
	high_water_file=
	lock_file=
	inputs_bundle_file=
	manifest_file=
	image_file=
	while [ "$#" -gt 0 ]; do
		case $1 in
			--release) [ "$#" -ge 2 ] || usage_error; release_file=$2; shift 2 ;;
			--signature) [ "$#" -ge 2 ] || usage_error; signature_file=$2; shift 2 ;;
			--hash) [ "$#" -ge 2 ] || usage_error; hash_file=$2; shift 2 ;;
			--trust) [ "$#" -ge 2 ] || usage_error; trust_file=$2; shift 2 ;;
			--trust-signature)
				[ "$#" -ge 2 ] || usage_error
				trust_signature_file=$2
				shift 2
				;;
			--roots) [ "$#" -ge 2 ] || usage_error; roots_file=$2; shift 2 ;;
			--state-dir) [ "$#" -ge 2 ] || usage_error; state_dir=$2; shift 2 ;;
			--high-water)
				[ "$#" -ge 2 ] || usage_error
				high_water_file=$2
				shift 2
				;;
			--lock) [ "$#" -ge 2 ] || usage_error; lock_file=$2; shift 2 ;;
			--inputs-bundle) [ "$#" -ge 2 ] || usage_error; inputs_bundle_file=$2; shift 2 ;;
			--manifest) [ "$#" -ge 2 ] || usage_error; manifest_file=$2; shift 2 ;;
			--image) [ "$#" -ge 2 ] || usage_error; image_file=$2; shift 2 ;;
			*) usage_error ;;
		esac
	done
	[ -n "$release_file" ] && [ -n "$signature_file" ] &&
		[ -n "$hash_file" ] && [ -n "$trust_file" ] &&
		[ -n "$trust_signature_file" ] && [ -n "$roots_file" ] &&
		[ -n "$state_dir" ] && [ -n "$high_water_file" ] &&
		[ -n "$lock_file" ] &&
		[ -n "$inputs_bundle_file" ] && [ -n "$manifest_file" ] &&
		[ -n "$image_file" ] || usage_error
	parse_release "$release_file"
	stable_snapshot "$signature_file" 'HostImage release signature'
	release_signature_file=$snapshot_path
	stable_snapshot "$hash_file" 'HostImage release hash'
	release_hash_file=$snapshot_path
	ensure_trust_current "$trust_file" "$state_dir" \
		"$trust_signature_file" "$roots_file" "$high_water_file"
	validate_release_key current verification
	expected_release_hash=$(sha256_file "$parsed_release_file" \
		'HostImage release')
	{
		printf '%s\n' \
			'schema=HostImageReleaseHash/v1' \
			"sha256=$expected_release_hash"
	} > "$work_dir/release.hash.expected"
	cmp -s "$release_hash_file" "$work_dir/release.hash.expected" ||
		die 'HostImage release hash record is invalid'
	printf '%s namespaces="%s" %s %s\n' \
		"$release_key_id" "$release_namespace" "$key_type" "$key_blob" \
		> "$work_dir/release-allowed"
	verify_signature "$parsed_release_file" "$release_signature_file" \
		"$work_dir/release-allowed" "$release_key_id" \
		"$release_namespace" 'HostImage release'
	verify_release_artifacts
	log "verified signed HostImage release envelope for signer $release_key_id"
}

main() {
	for required_command in chmod cmp cp cut grep id ln mktemp realpath rm \
		sed sha256sum sort ssh-keygen stat wc; do
		require_command "$required_command"
	done
	umask 077
	work_dir=$(mktemp -d /tmp/ajo-hostimage-release.XXXXXX) ||
		die 'cannot create work directory'
	case $work_dir in
		/tmp/ajo-hostimage-release.*) ;;
		*) die 'unexpected work directory' ;;
	esac

	command=${1:-}
	case $command in
		trust-create) shift; command_trust_create "$@" ;;
		trust-sign) shift; command_trust_sign "$@" ;;
		trust-accept) shift; command_trust_accept "$@" ;;
		release-create) shift; command_release_create "$@" ;;
		release-sign) shift; command_release_sign "$@" ;;
		release-verify) shift; command_release_verify "$@" ;;
		--help|-h) show_usage '[ajo] ' ;;
		*) usage_error ;;
	esac
}

trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
main "$@"
