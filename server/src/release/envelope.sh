#!/bin/sh
# Private release module; shares the command's validated context.
# shellcheck disable=SC2154
parse_release() {
	release_file=$1
	stable_snapshot "$release_file" 'HostImage release'
	release_file=$snapshot_path
	# The command signs or verifies this immutable snapshot, never the caller's path.
	# shellcheck disable=SC2034
	parsed_release_file=$release_file

	release_schema=
	release_key_id=
	release_generation=
	release_lock_hash=
	release_manifest_hash=
	release_image_hash=
	release_extra=
	{
		IFS= read -r release_schema || :
		IFS= read -r release_key_id || :
		IFS= read -r release_generation || :
		IFS= read -r release_lock_hash || :
		IFS= read -r release_manifest_hash || :
		IFS= read -r release_image_hash || :
		IFS= read -r release_extra || :
	} < "$release_file"
	[ "$release_schema" = 'schema=HostImageRelease/v2' ] ||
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
			'schema=HostImageRelease/v2' \
			"key_id=$release_key_id" \
			"trust_generation=$release_generation" \
			"inputs_lock_sha256=$release_lock_hash" \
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
