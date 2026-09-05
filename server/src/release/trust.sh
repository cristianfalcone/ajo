#!/bin/sh
# Private release module; shares the command's validated context.
# shellcheck disable=SC2154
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
			# Output consumed by trust acceptance.
			# shellcheck disable=SC2034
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
		# Output consumed by interruption-safe trust acceptance.
		# shellcheck disable=SC2034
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
