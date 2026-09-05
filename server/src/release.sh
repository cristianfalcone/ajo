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

release_modules=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)/release
for module in files trust envelope; do
	source_module=$release_modules/$module.sh
	if [ ! -f "$source_module" ] || [ -L "$source_module" ] ||
		[ "$(readlink -f "$source_module")" != "$source_module" ]; then
		printf '[ajo] [error] invalid source module: %s\n' "$source_module" >&2
		exit 1
	fi
done
# shellcheck source=release/files.sh
. "$release_modules/files.sh"
# shellcheck source=release/trust.sh
. "$release_modules/trust.sh"
# shellcheck source=release/envelope.sh
. "$release_modules/envelope.sh"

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

# The three release commands share a closed option set, with mode-specific fields.
release_arguments() {
	argument_mode=$1
	shift
	output_file=
	release_file=
	lock_file=
	manifest_file=
	image_file=
	release_key_id=
	trust_file=
	trust_signature_file=
	roots_file=
	state_dir=
	high_water_file=
	identity_file=
	signature_file=
	hash_file=
	while [ "$#" -gt 0 ]; do
		[ "$#" -ge 2 ] || usage_error
		case $argument_mode:$1 in
			create:--output) output_file=$2 ;;
			create:--key-id) release_key_id=$2 ;;
			create:--lock|verify:--lock) lock_file=$2 ;;
			create:--manifest|verify:--manifest) manifest_file=$2 ;;
			create:--image|verify:--image) image_file=$2 ;;
			sign:--release|verify:--release) release_file=$2 ;;
			sign:--signature|verify:--signature) signature_file=$2 ;;
			sign:--hash|verify:--hash) hash_file=$2 ;;
			sign:--identity) identity_file=$2 ;;
			*:--trust) trust_file=$2 ;;
			*:--trust-signature) trust_signature_file=$2 ;;
			*:--roots) roots_file=$2 ;;
			*:--state-dir) state_dir=$2 ;;
			*:--high-water) high_water_file=$2 ;;
			*) usage_error ;;
		esac
		shift 2
	done
}

command_release_create() {
	release_arguments create "$@"
	[ -n "$output_file" ] && [ -n "$lock_file" ] &&
		[ -n "$manifest_file" ] &&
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
	release_manifest_digest=$(stable_sha256 "$manifest_file" \
		'image manifest') ||
		die 'cannot bind image manifest'
	release_image_digest=$(stable_sha256 "$image_file" \
		'HostImage artifact') ||
		die 'cannot bind HostImage artifact'
	{
		printf '%s\n' \
			'schema=HostImageRelease/v2' \
			"key_id=$release_key_id" \
			"trust_generation=$release_generation" \
			"inputs_lock_sha256=$release_lock_digest" \
			"manifest_sha256=$release_manifest_digest" \
			"image_sha256=$release_image_digest"
	} > "$work_dir/release.new"
	parse_release "$work_dir/release.new"
	publish_file "$work_dir/release.new" "$output_file" 'HostImage release'
	log "created HostImage release for signer $release_key_id"
}

command_release_sign() {
	release_arguments sign "$@"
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
	release_arguments verify "$@"
	[ -n "$release_file" ] && [ -n "$signature_file" ] &&
		[ -n "$hash_file" ] && [ -n "$trust_file" ] &&
		[ -n "$trust_signature_file" ] && [ -n "$roots_file" ] &&
		[ -n "$state_dir" ] && [ -n "$high_water_file" ] &&
		[ -n "$lock_file" ] && [ -n "$manifest_file" ] &&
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
