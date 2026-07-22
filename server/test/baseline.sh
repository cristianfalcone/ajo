#!/bin/sh

baseline_artifact_output_dir=
baseline_artifact_output_identity=
baseline_artifact_work_dir=
baseline_artifact_work_prefix=
baseline_artifact_work_identity=
baseline_artifact_manifest_identity=
baseline_artifact_keys=
baseline_artifact_result=
baseline_artifact_checksums_sha256=
baseline_artifact_commit_temporary_identity=
baseline_artifact_commit_identity=
baseline_creation_signal_status=

baseline_defer_creation_signal() {
	[ -n "$baseline_creation_signal_status" ] || baseline_creation_signal_status=$1
	[ -n "${pending_test_signal_status:-}" ] || pending_test_signal_status=$1
}

baseline_begin_creation_section() {
	baseline_creation_signal_status=
	trap 'baseline_defer_creation_signal 129' HUP
	trap 'baseline_defer_creation_signal 130' INT
	trap 'baseline_defer_creation_signal 143' TERM
}

baseline_restore_test_run_traps() {
	if command -v install_test_run_traps >/dev/null 2>&1; then
		install_test_run_traps
	else
		trap 'exit 129' HUP
		trap 'exit 130' INT
		trap 'exit 143' TERM
	fi
}

baseline_finish_creation_section() {
	baseline_creation_status=$1
	baseline_restore_test_run_traps
	if [ -n "$baseline_creation_signal_status" ]; then
		exit "$baseline_creation_signal_status"
	fi
	return "$baseline_creation_status"
}

baseline_artifact_error() {
	error "$1"
}

baseline_artifact_directory_identity() {
	baseline_identity_path=$1
	[ -d "$baseline_identity_path" ] && [ ! -L "$baseline_identity_path" ] || return 1
	baseline_identity=$(stat -c '%d:%i' -- "$baseline_identity_path" 2>/dev/null) || return 1
	case $baseline_identity in
		*:*:*) return 1 ;;
		*:*) ;;
		*) return 1 ;;
	esac
	baseline_identity_device=${baseline_identity%%:*}
	baseline_identity_inode=${baseline_identity#*:}
	case $baseline_identity_device:$baseline_identity_inode in
		:*|*:|*[!0-9:]*) return 1 ;;
	esac
	printf '%s\n' "$baseline_identity"
}

baseline_artifact_directory_is_private() {
	baseline_private_directory_path=$1
	baseline_private_directory_owner=$(id -u 2>/dev/null) || return 1
	[ "$(stat -c '%u:%a:%F' -- "$baseline_private_directory_path" \
		2>/dev/null)" = "$baseline_private_directory_owner:700:directory" ]
}

baseline_creation_directory_is_private() {
	(
		trap '' HUP INT TERM
		baseline_artifact_directory_is_private "$1"
	)
}

baseline_creation_directory_identity() {
	(
		trap '' HUP INT TERM
		baseline_artifact_directory_identity "$1"
	)
}

baseline_creation_directory_is_owned() {
	(
		trap '' HUP INT TERM
		baseline_creation_expected_identity=$2
		baseline_creation_observed_identity=$(baseline_artifact_directory_identity \
			"$1") || exit 1
		[ "$baseline_creation_observed_identity" = \
			"$baseline_creation_expected_identity" ] && \
			baseline_artifact_directory_is_private "$1"
	)
}

baseline_create_private_directory() {
	baseline_create_path=$1
	baseline_created_directory_identity=
	baseline_create_umask=$(umask) || return 1
	umask 077
	if mkdir -m 0700 -- "$baseline_create_path" 2>/dev/null; then
		baseline_create_status=0
	else
		baseline_create_status=$?
	fi
	umask "$baseline_create_umask" || return 1
	if [ "$baseline_create_status" -ne 0 ]; then
		if [ -e "$baseline_create_path" ] || [ -L "$baseline_create_path" ]; then
			return 2
		fi
		return 1
	fi
	if baseline_creation_directory_is_private "$baseline_create_path"; then
		baseline_created_directory_identity=$(baseline_creation_directory_identity \
			"$baseline_create_path") || {
				[ -n "$baseline_creation_signal_status" ] && \
					[ -n "$baseline_created_directory_identity" ] && \
					baseline_creation_directory_is_owned \
						"$baseline_create_path" \
						"$baseline_created_directory_identity" || return 2
			}
		return 0
	fi
	if [ -e "$baseline_create_path" ] || [ -L "$baseline_create_path" ]; then
		return 2
	fi
	return 1
}

baseline_artifact_work_is_owned() {
	[ -n "$baseline_artifact_work_dir" ] && \
		[ -n "$baseline_artifact_work_identity" ] || return 1
	baseline_current_work_identity=$(baseline_artifact_directory_identity \
		"$baseline_artifact_work_dir") || return 1
	[ "$baseline_current_work_identity" = "$baseline_artifact_work_identity" ] && \
		baseline_artifact_directory_is_private "$baseline_artifact_work_dir"
}

baseline_artifact_output_is_owned() {
	[ -n "$baseline_artifact_output_dir" ] && \
		[ -n "$baseline_artifact_output_identity" ] || return 1
	baseline_current_output_identity=$(baseline_artifact_directory_identity \
		"$baseline_artifact_output_dir") || return 1
	[ "$baseline_current_output_identity" = "$baseline_artifact_output_identity" ] && \
		baseline_artifact_directory_is_private "$baseline_artifact_output_dir"
}

baseline_artifact_file_identity() {
	baseline_file_identity_path=$1
	[ -f "$baseline_file_identity_path" ] && \
		[ ! -L "$baseline_file_identity_path" ] || return 1
	baseline_file_identity=$(stat -c '%d:%i' -- \
		"$baseline_file_identity_path" 2>/dev/null) || return 1
	case $baseline_file_identity in
		*:*:*) return 1 ;;
		*:*) ;;
		*) return 1 ;;
	esac
	baseline_file_identity_device=${baseline_file_identity%%:*}
	baseline_file_identity_inode=${baseline_file_identity#*:}
	case $baseline_file_identity_device:$baseline_file_identity_inode in
		:*|*:|*[!0-9:]*) return 1 ;;
	esac
	printf '%s\n' "$baseline_file_identity"
}

baseline_artifact_file_has_identity() {
	baseline_expected_file_identity=$2
	[ -n "$baseline_expected_file_identity" ] || return 1
	baseline_current_file_identity=$(baseline_artifact_file_identity "$1") || return 1
	[ "$baseline_current_file_identity" = "$baseline_expected_file_identity" ]
}

baseline_artifact_name_is_valid() {
	case ${1:-} in
		''|[!a-z0-9]*|*[!a-z0-9._-]*) return 1 ;;
		*) return 0 ;;
	esac
}

baseline_artifact_require_owned_work() {
	[ -n "$baseline_artifact_work_dir" ] || {
		baseline_artifact_error 'no baseline artifact is active'
		return 1
	}
	baseline_artifact_work_is_owned || {
		baseline_artifact_error 'baseline staging directory identity, owner, or mode changed'
		return 1
	}
}

baseline_artifact_prepare_capture() {
	baseline_capture_first_name=$1
	baseline_capture_second_name=${2:-}
	baseline_artifact_name_is_valid "$baseline_capture_first_name" || {
		baseline_artifact_error 'invalid baseline evidence filename'
		return 1
	}
	if [ -n "$baseline_capture_second_name" ]; then
		baseline_artifact_name_is_valid "$baseline_capture_second_name" || {
			baseline_artifact_error 'invalid baseline evidence filename'
			return 1
		}
		[ "$baseline_capture_first_name" != "$baseline_capture_second_name" ] || {
			baseline_artifact_error 'baseline capture destinations must be distinct'
			return 1
		}
	fi
	baseline_artifact_require_owned_work || return 1
	for baseline_capture_name in \
		"$baseline_capture_first_name" "$baseline_capture_second_name"; do
		[ -n "$baseline_capture_name" ] || continue
		baseline_capture_path=$baseline_artifact_work_dir/$baseline_capture_name
		if [ -e "$baseline_capture_path" ] || [ -L "$baseline_capture_path" ]; then
			baseline_artifact_error 'baseline evidence destination already exists'
			baseline_artifact_work_identity=
			return 1
		fi
	done
}

baseline_artifact_begin_noclobber() {
	case $- in
		*C*) baseline_capture_restore_noclobber=false ;;
		*) baseline_capture_restore_noclobber=true; set -C ;;
	esac
}

baseline_artifact_end_noclobber() {
	[ "$baseline_capture_restore_noclobber" = false ] || set +C
}

baseline_artifact_finish_capture() {
	baseline_capture_command_status=$1
	shift
	if ! baseline_artifact_require_owned_work; then
		baseline_artifact_work_identity=
		return 1
	fi
	while [ "$#" -gt 0 ]; do
		baseline_capture_name=$1
		baseline_capture_expected_identity=$2
		shift 2
		baseline_artifact_file_has_identity \
			"$baseline_artifact_work_dir/$baseline_capture_name" \
			"$baseline_capture_expected_identity" || {
				baseline_artifact_error 'baseline evidence capture identity changed'
				baseline_artifact_work_identity=
				return 1
			}
	done
	return "$baseline_capture_command_status"
}

baseline_artifact_capture_file() {
	baseline_capture_output_name=$1
	shift
	baseline_artifact_prepare_capture "$baseline_capture_output_name" || return 1
	baseline_capture_output_path=$baseline_artifact_work_dir/$baseline_capture_output_name
	baseline_artifact_begin_noclobber
	if { command exec 8> "$baseline_capture_output_path"; } 2>/dev/null; then
		baseline_capture_open_status=0
	else
		baseline_capture_open_status=$?
	fi
	baseline_artifact_end_noclobber
	if [ "$baseline_capture_open_status" -ne 0 ]; then
		if [ -e "$baseline_capture_output_path" ] || [ -L "$baseline_capture_output_path" ]; then
			baseline_artifact_work_identity=
		fi
		baseline_artifact_error 'cannot create baseline evidence without replacement'
		return 1
	fi
	baseline_capture_output_identity=$(baseline_artifact_file_identity \
		"$baseline_capture_output_path") || {
			command exec 8>&-
			baseline_artifact_work_identity=
			baseline_artifact_error 'cannot identify baseline evidence capture'
			return 1
		}
	if "$@" >&8; then
		baseline_capture_status=0
	else
		baseline_capture_status=$?
	fi
	command exec 8>&-
	baseline_artifact_finish_capture "$baseline_capture_status" \
		"$baseline_capture_output_name" "$baseline_capture_output_identity"
}

baseline_artifact_capture_files() {
	baseline_capture_output_name=$1
	baseline_capture_error_name=$2
	shift 2
	baseline_artifact_prepare_capture "$baseline_capture_output_name" \
		"$baseline_capture_error_name" || return 1
	baseline_capture_output_path=$baseline_artifact_work_dir/$baseline_capture_output_name
	baseline_capture_error_path=$baseline_artifact_work_dir/$baseline_capture_error_name
	baseline_artifact_begin_noclobber
	if { command exec 8> "$baseline_capture_output_path"; } 2>/dev/null; then
		baseline_capture_output_open_status=0
	else
		baseline_capture_output_open_status=$?
	fi
	if [ "$baseline_capture_output_open_status" -eq 0 ] && \
		{ command exec 9> "$baseline_capture_error_path"; } 2>/dev/null; then
		baseline_capture_error_open_status=0
	else
		baseline_capture_error_open_status=$?
	fi
	baseline_artifact_end_noclobber
	if [ "$baseline_capture_output_open_status" -ne 0 ] || \
		[ "$baseline_capture_error_open_status" -ne 0 ]; then
		command exec 8>&- 9>&-
		baseline_artifact_work_identity=
		baseline_artifact_error 'cannot create baseline evidence without replacement'
		return 1
	fi
	if baseline_capture_output_identity=$(baseline_artifact_file_identity \
		"$baseline_capture_output_path") && \
		baseline_capture_error_identity=$(baseline_artifact_file_identity \
			"$baseline_capture_error_path"); then
		:
	else
		command exec 8>&- 9>&-
		baseline_artifact_work_identity=
		baseline_artifact_error 'cannot identify baseline evidence capture'
		return 1
	fi
	if "$@" >&8 2>&9; then
		baseline_capture_status=0
	else
		baseline_capture_status=$?
	fi
	command exec 8>&- 9>&-
	baseline_artifact_finish_capture "$baseline_capture_status" \
		"$baseline_capture_output_name" "$baseline_capture_output_identity" \
		"$baseline_capture_error_name" "$baseline_capture_error_identity"
}

baseline_artifact_capture_combined_file() {
	baseline_capture_output_name=$1
	shift
	baseline_artifact_prepare_capture "$baseline_capture_output_name" || return 1
	baseline_capture_output_path=$baseline_artifact_work_dir/$baseline_capture_output_name
	baseline_artifact_begin_noclobber
	if { command exec 8> "$baseline_capture_output_path"; } 2>/dev/null; then
		baseline_capture_open_status=0
	else
		baseline_capture_open_status=$?
	fi
	baseline_artifact_end_noclobber
	if [ "$baseline_capture_open_status" -ne 0 ]; then
		if [ -e "$baseline_capture_output_path" ] || [ -L "$baseline_capture_output_path" ]; then
			baseline_artifact_work_identity=
		fi
		baseline_artifact_error 'cannot create baseline evidence without replacement'
		return 1
	fi
	baseline_capture_output_identity=$(baseline_artifact_file_identity \
		"$baseline_capture_output_path") || {
			command exec 8>&-
			baseline_artifact_work_identity=
			baseline_artifact_error 'cannot identify baseline evidence capture'
			return 1
		}
	if "$@" >&8 2>&8; then
		baseline_capture_status=0
	else
		baseline_capture_status=$?
	fi
	command exec 8>&-
	baseline_artifact_finish_capture "$baseline_capture_status" \
		"$baseline_capture_output_name" "$baseline_capture_output_identity"
}

baseline_artifact_capture_stderr_file() {
	baseline_capture_error_name=$1
	shift
	baseline_artifact_prepare_capture "$baseline_capture_error_name" || return 1
	baseline_capture_error_path=$baseline_artifact_work_dir/$baseline_capture_error_name
	baseline_artifact_begin_noclobber
	if { command exec 8> "$baseline_capture_error_path"; } 2>/dev/null; then
		baseline_capture_open_status=0
	else
		baseline_capture_open_status=$?
	fi
	baseline_artifact_end_noclobber
	if [ "$baseline_capture_open_status" -ne 0 ]; then
		if [ -e "$baseline_capture_error_path" ] || [ -L "$baseline_capture_error_path" ]; then
			baseline_artifact_work_identity=
		fi
		baseline_artifact_error 'cannot create baseline evidence without replacement'
		return 1
	fi
	baseline_capture_error_identity=$(baseline_artifact_file_identity \
		"$baseline_capture_error_path") || {
			command exec 8>&-
			baseline_artifact_work_identity=
			baseline_artifact_error 'cannot identify baseline evidence capture'
			return 1
		}
	if "$@" >/dev/null 2>&8; then
		baseline_capture_status=0
	else
		baseline_capture_status=$?
	fi
	command exec 8>&-
	baseline_artifact_finish_capture "$baseline_capture_status" \
		"$baseline_capture_error_name" "$baseline_capture_error_identity"
}

baseline_artifact_write_file() {
	baseline_write_name=$1
	shift
	[ "$#" -gt 0 ] || {
		baseline_artifact_error 'baseline evidence writer is required'
		return 1
	}
	baseline_artifact_capture_file "$baseline_write_name" "$@"
}

baseline_artifact_sha256() {
	baseline_sha256=$(sha256sum "$1" 2>/dev/null | awk '
		NR == 1 && length($1) == 64 && $1 ~ /^[0-9a-f]+$/ {
			value = $1
			next
		}
		{ invalid = 1 }
		END { if (NR == 1 && !invalid) print value; else exit 1 }
	') || return 1
	case $baseline_sha256 in
		''|*[!0-9a-f]*) return 1 ;;
	esac
	[ "${#baseline_sha256}" -eq 64 ] || return 1
	printf '%s\n' "$baseline_sha256"
}

baseline_artifact_commit_is_valid() {
	[ -n "$baseline_artifact_result" ] && \
		[ -n "$baseline_artifact_checksums_sha256" ] && \
		[ -n "$baseline_artifact_commit_identity" ] || return 1
	baseline_artifact_output_is_owned || return 1
	baseline_commit_file=$baseline_artifact_output_dir/commit.tsv
	baseline_current_commit_identity=$(baseline_artifact_file_identity \
		"$baseline_commit_file") || return 1
	[ "$baseline_current_commit_identity" = \
		"$baseline_artifact_commit_identity" ] || return 1
	[ ! -e "$baseline_artifact_output_dir/.commit.tsv.tmp" ] && \
		[ ! -L "$baseline_artifact_output_dir/.commit.tsv.tmp" ] || return 1
	baseline_current_checksums_sha256=$(baseline_artifact_sha256 \
		"$baseline_artifact_output_dir/checksums.sha256") || return 1
	[ "$baseline_current_checksums_sha256" = \
		"$baseline_artifact_checksums_sha256" ] || return 1
	awk -F '\t' \
		-v expected_result="$baseline_artifact_result" \
		-v expected_checksums="$baseline_artifact_checksums_sha256" '
		NR == 1 {
			if (NF != 2 || $1 != "schema" ||
			    $2 != "ajo.baseline.commit.v1") invalid = 1
			next
		}
		NR == 2 {
			if (NF != 2 || $1 != "result" || $2 != expected_result) invalid = 1
			next
		}
		NR == 3 {
			if (NF != 2 || $1 != "checksums_sha256" ||
			    $2 != expected_checksums) invalid = 1
			next
		}
		{ invalid = 1 }
		END { if (invalid || NR != 3) exit 1 }
	' "$baseline_commit_file" >/dev/null 2>&1
}

reset_baseline_artifact_state() {
	baseline_artifact_output_dir=
	baseline_artifact_output_identity=
	baseline_artifact_work_dir=
	baseline_artifact_work_prefix=
	baseline_artifact_work_identity=
	baseline_artifact_manifest_identity=
	baseline_artifact_keys=
	baseline_artifact_result=
	baseline_artifact_checksums_sha256=
	baseline_artifact_commit_temporary_identity=
	baseline_artifact_commit_identity=
}

start_baseline_artifact() {
	baseline_requested_output=${1:-}
	[ -n "$baseline_requested_output" ] || {
		baseline_artifact_error 'baseline output directory is required'
		return 1
	}
	baseline_output_tab=$(printf '\t')
	baseline_output_carriage_return=$(printf '\r')
	case $baseline_requested_output in
		*"$baseline_output_tab"*|*"$baseline_output_carriage_return"*|*'
'*)
			baseline_artifact_error 'baseline output directory contains control characters'
			return 1
			;;
	esac
	if ! printf '%s' "$baseline_requested_output" | LC_ALL=C awk '
		/[[:cntrl:]]/ { invalid = 1 }
		END { exit invalid ? 1 : 0 }
	'; then
		baseline_artifact_error 'baseline output directory contains control characters'
		return 1
	fi
	[ -z "$baseline_artifact_work_dir" ] || {
		baseline_artifact_error 'a baseline artifact is already active'
		return 1
	}

	case $baseline_requested_output in
		*/*)
			baseline_requested_parent=${baseline_requested_output%/*}
			baseline_requested_name=${baseline_requested_output##*/}
			[ -n "$baseline_requested_parent" ] || baseline_requested_parent=/
			;;
		*)
			baseline_requested_parent=.
			baseline_requested_name=$baseline_requested_output
			;;
	esac
	case $baseline_requested_name in
		''|.|..)
			baseline_artifact_error 'baseline output directory has an invalid name'
			return 1
			;;
	esac
	baseline_resolved_parent=$(CDPATH='' cd -- "$baseline_requested_parent" 2>/dev/null && pwd -P) || {
		baseline_artifact_error 'cannot resolve baseline output parent directory'
		return 1
	}
	baseline_artifact_output_dir=$baseline_resolved_parent/$baseline_requested_name
	if [ -e "$baseline_artifact_output_dir" ] || \
		[ -L "$baseline_artifact_output_dir" ]; then
		baseline_artifact_error 'baseline output directory already exists'
		reset_baseline_artifact_state
		return 1
	fi

	baseline_artifact_work_prefix=$baseline_resolved_parent/.$baseline_requested_name.tmp.
	case $$ in ''|*[!0-9]*|0|1) baseline_artifact_error 'invalid process identity'; return 1 ;; esac
	baseline_artifact_work_candidate=$baseline_artifact_work_prefix$$
	baseline_artifact_work_dir=$baseline_artifact_work_candidate
	case $baseline_artifact_work_dir in
		"$baseline_artifact_work_prefix"*) ;;
		*)
			baseline_artifact_error 'temporary directory command returned an unexpected path'
			reset_baseline_artifact_state
			return 1
			;;
	esac
	if [ -e "$baseline_artifact_work_dir" ] || \
		[ -L "$baseline_artifact_work_dir" ]; then
		baseline_artifact_error 'baseline staging directory already exists'
		reset_baseline_artifact_state
		return 1
	fi
	baseline_work_suffix=${baseline_artifact_work_dir#"$baseline_artifact_work_prefix"}
	case $baseline_work_suffix in
		''|*/*)
			baseline_artifact_error 'temporary directory command returned an unexpected path'
			reset_baseline_artifact_state
			return 1
			;;
	esac
	baseline_artifact_work_identity=
	baseline_begin_creation_section
	if baseline_create_private_directory "$baseline_artifact_work_dir"; then
		baseline_artifact_work_identity=$baseline_created_directory_identity
	else
		baseline_create_result=$?
		baseline_artifact_error 'cannot create baseline staging directory'
		if [ "$baseline_create_result" -eq 1 ]; then
			baseline_artifact_work_dir=
		fi
		baseline_finish_creation_section 1
		return $?
	fi
	baseline_finish_creation_section 0 || return 1
	if ! baseline_artifact_capture_file manifest.tsv : 2>/dev/null; then
		baseline_artifact_error 'cannot create baseline manifest'
		abandon_baseline_artifact
		return 1
	fi
	baseline_artifact_manifest_identity=$(baseline_artifact_file_identity \
		"$baseline_artifact_work_dir/manifest.tsv") || {
			baseline_artifact_error 'cannot identify baseline manifest'
			abandon_baseline_artifact
			return 1
		}
	baseline_artifact_keys='|'
}

append_baseline_field() {
	baseline_field_key=${1:-}
	baseline_field_value=${2:-}
	baseline_artifact_require_owned_work || return 1
	baseline_artifact_file_has_identity "$baseline_artifact_work_dir/manifest.tsv" \
		"$baseline_artifact_manifest_identity" || {
			baseline_artifact_error 'baseline manifest identity changed before append'
			return 1
		}
	case $baseline_field_key in
		''|[!a-z]*|*[!a-z0-9_]*)
			baseline_artifact_error 'invalid baseline manifest key'
			return 1
			;;
		*) ;;
	esac
	case $baseline_field_value in
		*'	'*|*'
'*)
			baseline_artifact_error 'baseline manifest values must be single-line TSV data'
			return 1
			;;
	esac
	if ! printf '%s' "$baseline_field_value" | LC_ALL=C awk '
		/[[:cntrl:]]/ { invalid = 1 }
		END { exit invalid ? 1 : 0 }
	'; then
		baseline_artifact_error 'baseline manifest values must not contain control characters'
		return 1
	fi
	case $baseline_artifact_keys in
		*"|$baseline_field_key|"*)
			baseline_artifact_error 'duplicate baseline manifest key'
			return 1
			;;
	esac
	if ! printf '%s\t%s\n' "$baseline_field_key" "$baseline_field_value" >> \
		"$baseline_artifact_work_dir/manifest.tsv" 2>/dev/null; then
		baseline_artifact_error 'cannot append baseline manifest field'
		return 1
	fi
	baseline_artifact_require_owned_work || return 1
	baseline_artifact_file_has_identity "$baseline_artifact_work_dir/manifest.tsv" \
		"$baseline_artifact_manifest_identity" || {
			baseline_artifact_error 'baseline manifest identity changed during append'
			return 1
		}
	baseline_artifact_keys=$baseline_artifact_keys$baseline_field_key'|'
}

copy_baseline_file() {
	baseline_source_file=${1:-}
	baseline_evidence_name=${2:-}
	baseline_artifact_require_owned_work || return 1
	[ -f "$baseline_source_file" ] && [ ! -L "$baseline_source_file" ] || {
		baseline_artifact_error 'baseline evidence source is not a regular file'
		return 1
	}
	baseline_evidence_source_identity=$(baseline_artifact_file_identity \
		"$baseline_source_file") || {
		baseline_artifact_error 'cannot identify baseline evidence source'
		return 1
	}
	baseline_artifact_name_is_valid "$baseline_evidence_name" || {
		baseline_artifact_error 'invalid baseline evidence filename'
		return 1
	}
	if ! baseline_artifact_capture_file "$baseline_evidence_name" \
		cat -- "$baseline_source_file"; then
		baseline_artifact_error 'cannot copy baseline evidence file'
		return 1
	fi
	baseline_artifact_file_has_identity "$baseline_source_file" \
		"$baseline_evidence_source_identity" || {
		baseline_artifact_error 'baseline evidence source changed during copy'
		return 1
	}
}

baseline_field_value() {
	baseline_lookup_key=$1
	awk -F '\t' -v lookup_key="$baseline_lookup_key" '
		$1 == lookup_key { value = $2; count++ }
		END { if (count == 1) print value; else exit 1 }
	' "$baseline_artifact_work_dir/manifest.tsv" 2>/dev/null
}

baseline_is_uint() {
	case ${1:-} in
		''|*[!0-9]*) return 1 ;;
		*) return 0 ;;
	esac
}

baseline_budget_compare() {
	baseline_budget_comparator=$1
	baseline_budget_actual=$2
	baseline_budget_limit=$3
	baseline_budget_enforcement=$4
	baseline_budget_comparison_result=pass
	case $baseline_budget_comparator in
		le)
			[ "$baseline_budget_actual" -le "$baseline_budget_limit" ] \
				2>/dev/null || baseline_budget_comparison_result=fail
			;;
		ge)
			[ "$baseline_budget_actual" -ge "$baseline_budget_limit" ] \
				2>/dev/null || baseline_budget_comparison_result=fail
			;;
		*) return 1 ;;
	esac
	case $baseline_budget_enforcement:$baseline_budget_comparison_result in
		hard:fail) baseline_budget_result=fail ;;
		hard:pass|monitor:fail|monitor:pass) ;;
		*) return 1 ;;
	esac
}

baseline_load_budget_inputs() {
	baseline_artifact_require_owned_work || return 1
	[ "$(baseline_field_value schema)" = ajo.baseline.digitalocean.v2 ] && \
		[ "$(baseline_field_value provider)" = digitalocean ] && \
		[ "$(baseline_field_value memory_mib)" = 512 ] && \
		[ "$(baseline_field_value cpu_count)" = 1 ] || return 1

	baseline_budget_artifact_source_bytes=$(baseline_field_value \
		artifact_source_bytes) || return 1
	baseline_budget_artifact_qcow2_bytes=$(baseline_field_value \
		artifact_qcow2_bytes) || return 1
	baseline_budget_artifact_qcow2_allocated_bytes=$(baseline_field_value \
		artifact_qcow2_allocated_bytes) || return 1
	baseline_budget_artifact_qcow2_virtual_bytes=$(baseline_field_value \
		artifact_qcow2_virtual_bytes) || return 1
	baseline_budget_filesystem_used_kib=$(baseline_field_value \
		filesystem_used_kib) || return 1
	baseline_budget_filesystem_reserved_kib=$(baseline_field_value \
		filesystem_reserved_kib) || return 1
	baseline_budget_package_count=$(baseline_field_value package_count) || return 1
	baseline_budget_package_installed_bytes=$(baseline_field_value \
		package_installed_bytes) || return 1
	baseline_budget_process_rss_sum_kib=$(baseline_field_value \
		process_rss_sum_kib) || return 1
	baseline_budget_openrc_runlevel_link_count=$(baseline_field_value \
		openrc_runlevel_link_count) || return 1
	baseline_budget_openrc_enabled_service_count=$(baseline_field_value \
		openrc_enabled_service_count) || return 1
	baseline_budget_openrc_started_service_count=$(baseline_field_value \
		openrc_started_service_count) || return 1
	baseline_budget_build_duration_ms=$(baseline_field_value build_duration_ms) || return 1
	baseline_budget_ssh_ready_duration_ms=$(baseline_field_value \
		ssh_ready_duration_ms) || return 1
	baseline_budget_bootstrap_ready_duration_ms=$(baseline_field_value \
		bootstrap_ready_duration_ms) || return 1
	baseline_budget_podman_pull_duration_ms=$(baseline_field_value \
		podman_pull_duration_ms) || return 1
	baseline_budget_podman_start_duration_ms=$(baseline_field_value \
		podman_start_duration_ms) || return 1
	baseline_budget_nginx_active=$(baseline_field_value nginx_active) || return 1
	baseline_budget_nginx_total_ms=$(baseline_field_value nginx_total_ms) || return 1
	baseline_budget_nginx_mean_us=$(baseline_field_value nginx_mean_us) || return 1
	baseline_budget_nginx_requests_per_second=$(baseline_field_value \
		nginx_requests_per_second) || return 1

	for baseline_budget_uint in \
		"$baseline_budget_artifact_source_bytes" \
		"$baseline_budget_artifact_qcow2_bytes" \
		"$baseline_budget_artifact_qcow2_allocated_bytes" \
		"$baseline_budget_artifact_qcow2_virtual_bytes" \
		"$baseline_budget_filesystem_used_kib" \
		"$baseline_budget_filesystem_reserved_kib" \
		"$baseline_budget_package_count" \
		"$baseline_budget_package_installed_bytes" \
		"$baseline_budget_process_rss_sum_kib" \
		"$baseline_budget_openrc_runlevel_link_count" \
		"$baseline_budget_openrc_enabled_service_count" \
		"$baseline_budget_openrc_started_service_count" \
		"$baseline_budget_build_duration_ms" \
		"$baseline_budget_ssh_ready_duration_ms" \
		"$baseline_budget_bootstrap_ready_duration_ms" \
		"$baseline_budget_podman_pull_duration_ms" \
		"$baseline_budget_podman_start_duration_ms"; do
		baseline_is_uint "$baseline_budget_uint" || return 1
		[ "$baseline_budget_uint" -ge 0 ] 2>/dev/null || return 1
	done

	case $baseline_budget_nginx_active in
		true)
			for baseline_budget_uint in \
				"$baseline_budget_nginx_total_ms" \
				"$baseline_budget_nginx_mean_us" \
				"$baseline_budget_nginx_requests_per_second"; do
				baseline_is_uint "$baseline_budget_uint" || return 1
				[ "$baseline_budget_uint" -ge 0 ] 2>/dev/null || return 1
			done
			;;
		false)
			[ "$baseline_budget_nginx_total_ms" = not_measured ] && \
				[ "$baseline_budget_nginx_mean_us" = not_measured ] && \
				[ "$baseline_budget_nginx_requests_per_second" = not_measured ] || return 1
			;;
		*) return 1 ;;
	esac
}

baseline_write_budget_row() {
	baseline_budget_row_metric=$1
	baseline_budget_row_enforcement=$2
	baseline_budget_row_comparator=$3
	baseline_budget_row_limit=$4
	baseline_budget_row_actual=$5
	baseline_budget_row_mode=${6:-evaluate}
	case $baseline_budget_row_mode in
		evaluate)
			baseline_budget_compare "$baseline_budget_row_comparator" \
				"$baseline_budget_row_actual" "$baseline_budget_row_limit" \
				"$baseline_budget_row_enforcement" || return 1
			baseline_budget_row_result=$baseline_budget_comparison_result
			;;
		skipped)
			[ "$baseline_budget_row_actual" = not_measured ] || return 1
			baseline_budget_row_result=skipped
			;;
		*) return 1 ;;
	esac
	printf '%s\t%s\t%s\t%s\t%s\t%s\n' \
		"$baseline_budget_row_metric" \
		"$baseline_budget_row_enforcement" \
		"$baseline_budget_row_comparator" \
		"$baseline_budget_row_limit" \
		"$baseline_budget_row_actual" \
		"$baseline_budget_row_result"
}

baseline_write_budget_report() {
	baseline_budget_result=pass
	printf 'schema\tajo.baseline.budgets.v1\nprofile\tajo.baseline.digitalocean.phase2.v1\nmetric\tenforcement\tcomparator\tlimit\tactual\tresult\n' || return 1
	baseline_write_budget_row artifact_source_bytes hard le 104857600 \
		"$baseline_budget_artifact_source_bytes" || return 1
	baseline_write_budget_row artifact_qcow2_bytes hard le 209715200 \
		"$baseline_budget_artifact_qcow2_bytes" || return 1
	baseline_write_budget_row artifact_qcow2_allocated_bytes hard le 209715200 \
		"$baseline_budget_artifact_qcow2_allocated_bytes" || return 1
	baseline_write_budget_row artifact_qcow2_virtual_bytes hard le 2147483648 \
		"$baseline_budget_artifact_qcow2_virtual_bytes" || return 1
	baseline_write_budget_row filesystem_used_kib hard le 196608 \
		"$baseline_budget_filesystem_used_kib" || return 1
	baseline_write_budget_row filesystem_reserved_kib hard le 131072 \
		"$baseline_budget_filesystem_reserved_kib" || return 1
	baseline_write_budget_row package_count hard le 112 \
		"$baseline_budget_package_count" || return 1
	baseline_write_budget_row package_installed_bytes hard le 184549376 \
		"$baseline_budget_package_installed_bytes" || return 1
	baseline_write_budget_row process_rss_sum_kib hard le 73728 \
		"$baseline_budget_process_rss_sum_kib" || return 1
	baseline_write_budget_row openrc_runlevel_link_count hard le 16 \
		"$baseline_budget_openrc_runlevel_link_count" || return 1
	baseline_write_budget_row openrc_enabled_service_count hard le 14 \
		"$baseline_budget_openrc_enabled_service_count" || return 1
	baseline_write_budget_row openrc_started_service_count hard le 12 \
		"$baseline_budget_openrc_started_service_count" || return 1
	baseline_write_budget_row build_duration_ms monitor le 45000 \
		"$baseline_budget_build_duration_ms" || return 1
	baseline_write_budget_row ssh_ready_duration_ms monitor le 10000 \
		"$baseline_budget_ssh_ready_duration_ms" || return 1
	baseline_write_budget_row bootstrap_ready_duration_ms monitor le 10000 \
		"$baseline_budget_bootstrap_ready_duration_ms" || return 1
	baseline_write_budget_row podman_pull_duration_ms monitor le 30000 \
		"$baseline_budget_podman_pull_duration_ms" || return 1
	baseline_write_budget_row podman_start_duration_ms monitor le 1000 \
		"$baseline_budget_podman_start_duration_ms" || return 1
	case $baseline_budget_nginx_active in
		true) baseline_budget_nginx_mode=evaluate ;;
		false) baseline_budget_nginx_mode=skipped ;;
		*) return 1 ;;
	esac
	baseline_write_budget_row nginx_total_ms monitor le 500 \
		"$baseline_budget_nginx_total_ms" "$baseline_budget_nginx_mode" || return 1
	baseline_write_budget_row nginx_mean_us monitor le 5000 \
		"$baseline_budget_nginx_mean_us" "$baseline_budget_nginx_mode" || return 1
	baseline_write_budget_row nginx_requests_per_second monitor ge 200 \
		"$baseline_budget_nginx_requests_per_second" \
		"$baseline_budget_nginx_mode" || return 1
	printf 'result\t%s\n' "$baseline_budget_result"
}

baseline_evaluate_budgets() {
	baseline_load_budget_inputs || return 1
	baseline_artifact_write_file budgets.tsv baseline_write_budget_report
}

baseline_validate_budget_evidence() {
	baseline_load_budget_inputs || return 1
	baseline_write_budget_report >/dev/null || return 1
	[ "$(baseline_field_value budget_profile)" = \
		ajo.baseline.digitalocean.phase2.v1 ] && \
		[ "$(baseline_field_value budget_status)" = "$baseline_budget_result" ] || return 1
	[ -f "$baseline_artifact_work_dir/budgets.tsv" ] && \
		[ ! -L "$baseline_artifact_work_dir/budgets.tsv" ] || return 1
	baseline_budget_expected_content=$(baseline_write_budget_report && \
		printf '%s' .) || return 1
	baseline_budget_actual_content=$(cat -- \
		"$baseline_artifact_work_dir/budgets.tsv" && printf '%s' .) || return 1
	[ "$baseline_budget_actual_content" = "$baseline_budget_expected_content" ]
}

baseline_has_schema() {
	baseline_schema_file=$1
	baseline_expected_schema=$2
	baseline_schema_format=${3:-tsv}
	if ! IFS= read -r baseline_schema_line < \
		"$baseline_artifact_work_dir/$baseline_schema_file"; then
		return 1
	fi
	case $baseline_schema_format in
		text) [ "$baseline_schema_line" = "schema=$baseline_expected_schema" ] ;;
		tsv) [ "$baseline_schema_line" = "schema	$baseline_expected_schema" ] ;;
		*) return 1 ;;
	esac
}

baseline_text_field_value() {
	baseline_text_file=$1
	baseline_text_key=$2
	awk -F '=' -v lookup_key="$baseline_text_key" '
		$1 == lookup_key { value = $2; count++ }
		END { if (count == 1) print value; else exit 1 }
	' "$baseline_artifact_work_dir/$baseline_text_file" 2>/dev/null
}

baseline_validate_host_text() {
	baseline_host_file=$1
	awk '
		function uint(candidate) { return candidate ~ /^[0-9]+$/ }
		BEGIN {
			keys["schema"] = 1
			keys["captured_at_unix"] = 1
			keys["kernel_release"] = 1
			keys["alpine_release_file_status"] = 1
			keys["alpine_release"] = 1
			keys["uptime_seconds"] = 1
			keys["cpu_logical_count"] = 1
			keys["memory_total_kib"] = 1
			keys["memory_available_kib"] = 1
			keys["processes_sampled"] = 1
			keys["processes_skipped"] = 1
			keys["process_rss_sum_kib"] = 1
			keys["root_total_kib"] = 1
			keys["root_used_kib"] = 1
			keys["root_available_kib"] = 1
			keys["apk_installed_packages"] = 1
			keys["openrc_runlevel_links"] = 1
		}
		{
			separator = index($0, "=")
			key = substr($0, 1, separator - 1)
			field_value = substr($0, separator + 1)
			if (separator < 2 || index(field_value, "=") || !(key in keys) ||
			    seen[key]++ || (field_value == "" && key != "alpine_release")) {
				bad = 1
				next
			}
			value[key] = field_value
		}
		END {
			if (bad || NR != 17 || value["schema"] != "ajo.metrics.host.v2" ||
			    value["kernel_release"] !~ /^[A-Za-z0-9][A-Za-z0-9._+-]*$/ ||
			    (value["alpine_release_file_status"] != "present" &&
			     value["alpine_release_file_status"] != "absent") ||
			    (value["alpine_release_file_status"] == "present" &&
			     value["alpine_release"] !~ /^[A-Za-z0-9][A-Za-z0-9._+-]*$/) ||
			    (value["alpine_release_file_status"] == "absent" &&
			     value["alpine_release"] != "")) exit 1
			numeric = "captured_at_unix uptime_seconds cpu_logical_count memory_total_kib memory_available_kib processes_sampled processes_skipped process_rss_sum_kib root_total_kib root_used_kib root_available_kib apk_installed_packages openrc_runlevel_links"
			split(numeric, numeric_keys, " ")
			for (numeric_index in numeric_keys)
				if (!uint(value[numeric_keys[numeric_index]])) exit 1
			if (value["captured_at_unix"] + 0 < 1 ||
			    value["cpu_logical_count"] + 0 < 1 ||
			    value["memory_total_kib"] + 0 < 1 ||
			    value["memory_available_kib"] + 0 > value["memory_total_kib"] + 0 ||
			    value["processes_sampled"] + 0 < 1 ||
			    value["root_total_kib"] + 0 < 1 ||
			    value["root_used_kib"] + value["root_available_kib"] >
			    value["root_total_kib"] + 0 ||
			    value["apk_installed_packages"] + 0 < 1 ||
			    value["openrc_runlevel_links"] + 0 < 1) exit 1
		}
	' "$baseline_artifact_work_dir/$baseline_host_file" >/dev/null 2>&1
}

baseline_validate_artifact_evidence() {
	baseline_expected_source_encoding=$(baseline_field_value artifact_source_encoding) || return 1
	baseline_expected_source_bytes=$(baseline_field_value artifact_source_bytes) || return 1
	baseline_expected_source_sha256=$(baseline_field_value artifact_source_sha256) || return 1
	baseline_expected_qcow2_bytes=$(baseline_field_value artifact_qcow2_bytes) || return 1
	baseline_expected_qcow2_allocated=$(baseline_field_value artifact_qcow2_allocated_bytes) || return 1
	baseline_expected_qcow2_virtual=$(baseline_field_value artifact_qcow2_virtual_bytes) || return 1
	baseline_expected_qcow2_sha256=$(baseline_field_value artifact_qcow2_sha256) || return 1
	awk -F '\t' \
		-v source_encoding="$baseline_expected_source_encoding" \
		-v source_bytes="$baseline_expected_source_bytes" \
		-v source_sha256="$baseline_expected_source_sha256" \
		-v qcow2_bytes="$baseline_expected_qcow2_bytes" \
		-v qcow2_allocated="$baseline_expected_qcow2_allocated" \
		-v qcow2_virtual="$baseline_expected_qcow2_virtual" \
		-v qcow2_sha256="$baseline_expected_qcow2_sha256" '
		NF != 2 { bad = 1 }
		NR == 1 && ($1 != "schema" || $2 != "ajo.baseline.artifact.v1") { bad = 1 }
		NR == 2 && ($1 != "source_encoding" || $2 != source_encoding) { bad = 1 }
		NR == 3 && ($1 != "source_bytes" || $2 != source_bytes) { bad = 1 }
		NR == 4 && ($1 != "source_sha256" || $2 != source_sha256) { bad = 1 }
		NR == 5 && ($1 != "qcow2_file_bytes" || $2 != qcow2_bytes) { bad = 1 }
		NR == 6 && ($1 != "qcow2_allocated_bytes" || $2 != qcow2_allocated) { bad = 1 }
		NR == 7 && ($1 != "qcow2_virtual_bytes" || $2 != qcow2_virtual) { bad = 1 }
		NR == 8 && ($1 != "qcow2_sha256" || $2 != qcow2_sha256) { bad = 1 }
		END { if (bad || NR != 8) exit 1 }
	' "$baseline_artifact_work_dir/artifact.tsv" >/dev/null 2>&1
}

baseline_validate_builder_evidence() {
	baseline_expected_builder_kernel=$(baseline_field_value builder_kernel_release) || return 1
	baseline_expected_builder_alpine=$(baseline_field_value builder_alpine_release) || return 1
	baseline_expected_builder_qemu=$(baseline_field_value builder_qemu_version) || return 1
	baseline_expected_builder_apk=$(baseline_field_value builder_apk_version) || return 1
	baseline_expected_qemu_machine=$(baseline_field_value qemu_machine) || return 1
	baseline_expected_qemu_acceleration=$(baseline_field_value qemu_acceleration) || return 1
	awk -F '\t' \
		-v kernel="$baseline_expected_builder_kernel" \
		-v alpine="$baseline_expected_builder_alpine" \
		-v qemu="$baseline_expected_builder_qemu" \
		-v apk="$baseline_expected_builder_apk" \
		-v machine="$baseline_expected_qemu_machine" \
		-v acceleration="$baseline_expected_qemu_acceleration" '
		NF != 2 { bad = 1 }
		NR == 1 && ($1 != "schema" || $2 != "ajo.baseline.builder.v1") { bad = 1 }
		NR == 2 && ($1 != "kernel_release" || $2 != kernel) { bad = 1 }
		NR == 3 && ($1 != "alpine_release" || $2 != alpine) { bad = 1 }
		NR == 4 && ($1 != "qemu_version" || $2 != qemu) { bad = 1 }
		NR == 5 && ($1 != "apk_version" || $2 != apk) { bad = 1 }
		NR == 6 && ($1 != "qemu_machine" || $2 != machine) { bad = 1 }
		NR == 7 && ($1 != "qemu_acceleration" || $2 != acceleration) { bad = 1 }
		END { if (bad || NR != 7) exit 1 }
	' "$baseline_artifact_work_dir/builder.tsv" >/dev/null 2>&1 || return 1
	[ "$(baseline_text_field_value builder-host.txt kernel_release)" = \
		"$baseline_expected_builder_kernel" ] &&
		[ "$(baseline_text_field_value builder-host.txt \
			alpine_release_file_status)" = present ] &&
		[ "$(baseline_text_field_value builder-host.txt alpine_release)" = \
		"$baseline_expected_builder_alpine" ]
}

baseline_validate_filesystem_evidence() {
	baseline_expected_total=$(baseline_field_value filesystem_total_kib) || return 1
	baseline_expected_used=$(baseline_field_value filesystem_used_kib) || return 1
	baseline_expected_available=$(baseline_field_value filesystem_available_kib) || return 1
	baseline_expected_reserved=$(baseline_field_value filesystem_reserved_kib) || return 1
	awk -F '\t' \
		-v total="$baseline_expected_total" \
		-v used="$baseline_expected_used" \
		-v available="$baseline_expected_available" \
		-v reserved="$baseline_expected_reserved" '
		NF != 2 { bad = 1 }
		NR == 1 && ($1 != "schema" || $2 != "ajo.baseline.filesystem.v1") { bad = 1 }
		NR == 2 && ($1 != "total_kib" || $2 != total) { bad = 1 }
		NR == 3 && ($1 != "used_kib" || $2 != used) { bad = 1 }
		NR == 4 && ($1 != "available_kib" || $2 != available) { bad = 1 }
		NR == 5 && ($1 != "reserved_kib" || $2 != reserved) { bad = 1 }
		END {
			if (bad || NR != 5 || total !~ /^[0-9]+$/ || used !~ /^[0-9]+$/ ||
			    available !~ /^[0-9]+$/ || reserved !~ /^[0-9]+$/ || total < 1 ||
			    used + available + reserved != total) exit 1
		}
	' "$baseline_artifact_work_dir/filesystem.tsv" >/dev/null 2>&1
}

baseline_validate_packages_evidence() {
	baseline_expected_package_count=$(baseline_field_value package_count) || return 1
	baseline_expected_package_bytes=$(baseline_field_value package_installed_bytes) || return 1
	awk -F '\t' \
		-v expected_count="$baseline_expected_package_count" \
		-v expected_bytes="$baseline_expected_package_bytes" '
		NR == 1 {
			if ($0 != "schema\tajo.baseline.packages.v1") bad = 1
			next
		}
		NR == 2 {
			if ($0 != "name\tversion\tinstalled_bytes\tdirect_dependencies\tprovided_capabilities") bad = 1
			next
		}
		{
			line = $0
			tabs = gsub(/\t/, "", line)
			if (tabs != 4 || $1 !~ /^[^[:space:]]+$/ ||
			    $2 !~ /^[^[:space:]]+$/ || $3 !~ /^[0-9]+$/ ||
			    $4 !~ /^[ -~]*$/ || $5 !~ /^[ -~]*$/ || seen[$1]++) {
				bad = 1
				next
			}
			count++
			bytes += $3
		}
		END {
			if (bad || NR < 3 || expected_count !~ /^[0-9]+$/ ||
			    expected_bytes !~ /^[0-9]+$/ || count != expected_count ||
			    bytes != expected_bytes) exit 1
		}
	' "$baseline_artifact_work_dir/packages.tsv" >/dev/null 2>&1
}

baseline_validate_package_closures_evidence() {
	baseline_expected_package_count=$(baseline_field_value package_count) || return 1
	baseline_expected_package_bytes=$(baseline_field_value package_installed_bytes) || return 1
	baseline_apk_command=$(command -v apk 2>/dev/null) || return 1
	case $baseline_apk_command in
		/*) ;;
		*) return 1 ;;
	esac
	case $baseline_apk_command in
		*[!A-Za-z0-9_./-]*) return 1 ;;
	esac
	[ -x "$baseline_apk_command" ] || return 1
	awk -F '\t' \
		-v expected_count="$baseline_expected_package_count" \
		-v expected_bytes="$baseline_expected_package_bytes" '
		function requirement_name(requirement, position) {
			position = match(requirement, /[<>=~@]/)
			if (position) return substr(requirement, 1, position - 1)
			return requirement
		}
		function target_satisfies(requirement, target, capability_count,
			capability_index, capabilities, capability) {
			requirement = requirement_name(requirement)
			if (target == requirement) return 1
			capability_count = package_provides[target] == "" ? 0 : \
				split(package_provides[target], capabilities, " ")
			for (capability_index = 1;
				capability_index <= capability_count; capability_index++) {
				capability = requirement_name(capabilities[capability_index])
				if (capability == requirement) return 1
			}
			return 0
		}
		FILENAME == ARGV[1] {
			if (FNR <= 2) next
			if (NF != 5 || $1 !~ /^[^[:space:]]+$/ ||
				$2 !~ /^[^[:space:]]+$/ || $3 !~ /^[0-9]+$/ ||
				($1 in package_version)) {
				bad = 1
				next
			}
			package_version[$1] = $2
			package_bytes[$1] = $3
			package_dependencies[$1] = $4
			package_provides[$1] = $5
			package_order[++package_count] = $1
			next
		}
		FNR == 1 {
			if ($0 != "schema\tajo.baseline.package-closures.v1") bad = 1
			next
		}
		FNR == 2 {
			if ($0 != "name\tversion\tinstalled_bytes\tresolved_dependencies\tdependency_closure_count\tdependency_closure_installed_bytes") bad = 1
			next
		}
		{
			if (NF != 6 || !($1 in package_version) || closure_seen[$1]++ ||
				(previous_name != "" && $1 <= previous_name) ||
				$2 != package_version[$1] || $3 != package_bytes[$1] ||
				$5 !~ /^[0-9]+$/ || $6 !~ /^[0-9]+$/ ||
				$5 > package_count - 1 || $6 > expected_bytes - $3) {
				bad = 1
				next
			}
			direct_count = $4 == "" ? 0 : split($4, direct, " ")
			for (direct_index = 1; direct_index <= direct_count; direct_index++) {
				dependency = direct[direct_index]
				if (dependency == "" || !(dependency in package_version) ||
					(direct_index > 1 && dependency <= direct[direct_index - 1])) {
					bad = 1
					continue
				}
				adjacency[$1 SUBSEP direct_index] = dependency
			}
			adjacency_count[$1] = direct_count
			recorded_closure_count[$1] = $5
			recorded_closure_bytes[$1] = $6
			previous_name = $1
			closure_row_count++
		}
		END {
			if (bad || expected_count !~ /^[0-9]+$/ ||
				expected_bytes !~ /^[0-9]+$/ || package_count != expected_count ||
				closure_row_count != expected_count) exit 1
			for (package_index = 1; package_index <= package_count; package_index++) {
				root = package_order[package_index]
				requirement_count = package_dependencies[root] == "" ? 0 : \
					split(package_dependencies[root], requirements, " ")
				for (requirement_index = 1;
					requirement_index <= requirement_count; requirement_index++) {
					requirement = requirements[requirement_index]
					if (requirement == "" || substr(requirement, 1, 1) == "!") continue
					requirement_matched = 0
					for (direct_index = 1;
						direct_index <= adjacency_count[root]; direct_index++) {
						dependency = adjacency[root SUBSEP direct_index]
						if (target_satisfies(requirement, dependency))
							requirement_matched = 1
					}
					if (!requirement_matched) bad = 1
				}
				for (direct_index = 1;
					direct_index <= adjacency_count[root]; direct_index++) {
					dependency = adjacency[root SUBSEP direct_index]
					dependency_matched = 0
					for (requirement_index = 1;
						requirement_index <= requirement_count; requirement_index++) {
						requirement = requirements[requirement_index]
						if (requirement != "" && substr(requirement, 1, 1) != "!" &&
							target_satisfies(requirement, dependency))
							dependency_matched = 1
					}
					if (!dependency_matched) bad = 1
				}

				seen[root SUBSEP root] = 1
				closure_count = closure_bytes = 0
				closure_changed = 1
				while (closure_changed) {
					closure_changed = 0
					for (closure_index = 1;
						closure_index <= package_count; closure_index++) {
						current = package_order[closure_index]
						if (!((root SUBSEP current) in seen)) continue
						for (direct_index = 1;
							direct_index <= adjacency_count[current]; direct_index++) {
							dependency = adjacency[current SUBSEP direct_index]
							if ((root SUBSEP dependency) in seen) continue
							seen[root SUBSEP dependency] = 1
							closure_count++
							closure_bytes += package_bytes[dependency]
							closure_changed = 1
						}
					}
				}
				if (closure_count != recorded_closure_count[root] ||
					closure_bytes != recorded_closure_bytes[root]) bad = 1
			}
			if (bad) exit 1
		}
	' "$baseline_artifact_work_dir/packages.tsv" \
		"$baseline_artifact_work_dir/package-closures.tsv" >/dev/null 2>&1 || return 1

	if ! awk -F '\t' '
		function constraint_name(constraint, position) {
			position = match(constraint, /[<>=~@]/)
			if (position) return substr(constraint, 1, position - 1)
			return constraint
		}
		function constraint_operator(constraint, position, suffix, operator) {
			position = match(constraint, /[<>=~]/)
			if (!position) return ""
			suffix = substr(constraint, position)
			operator = suffix
			sub(/[^<>=~].*$/, "", operator)
			return operator
		}
		function constraint_version(constraint, position, suffix, operator) {
			position = match(constraint, /[<>=~]/)
			if (!position) return ""
			suffix = substr(constraint, position)
			operator = suffix
			sub(/[^<>=~].*$/, "", operator)
			return substr(suffix, length(operator) + 1)
		}
		function capability_is_canonical(capability, name, operator, version) {
			if (capability == "" || capability ~ /[[:space:]@]/) return 0
			name = constraint_name(capability)
			operator = constraint_operator(capability)
			version = constraint_version(capability)
			if (name == "") return 0
			if (operator == "") return capability == name
			return operator == "=" && version ~ \
				/^[0-9][A-Za-z0-9._+~-]*$/ && \
				capability == name "=" version
		}
		function requirement_is_supported(requirement, body, position, prefix,
			tag_position, name, tag, operator, version) {
			body = substr(requirement, 1, 1) == "!" ? substr(requirement, 2) : \
				requirement
			if (body == "") return 0
			position = match(body, /[<>=~]/)
			prefix = position ? substr(body, 1, position - 1) : body
			tag_position = index(prefix, "@")
			if (tag_position) {
				name = substr(prefix, 1, tag_position - 1)
				tag = substr(prefix, tag_position + 1)
				if (tag == "" || index(tag, "@")) return 0
			} else {
				name = prefix
				tag = ""
			}
			if (name == "" || name ~ /[!<>=~@[:space:]]/ ||
				tag ~ /[!<>=~@[:space:]]/) return 0
			operator = constraint_operator(body)
			version = constraint_version(body)
			if (!position) return operator == "" && version == ""
			if (operator != "=" && operator != "<" && operator != "<=" &&
				operator != ">" && operator != ">=") return 0
			return version ~ /^[0-9][A-Za-z0-9._+~-]*$/
		}
		function emit_candidate(requirement, target, requirement_name, operator,
			expected, capability_count, capability_index, capabilities,
			capability, capability_name, capability_operator,
			capability_version) {
			requirement_name = constraint_name(requirement)
			operator = constraint_operator(requirement)
			expected = constraint_version(requirement)
			if (target == requirement_name) {
				if (operator == "") print "candidate", "any", "-", "-"
				else print "candidate", operator, package_version[target], expected
			}
			capability_count = package_provides[target] == "" ? 0 : \
				split(package_provides[target], capabilities, " ")
			for (capability_index = 1;
				capability_index <= capability_count; capability_index++) {
				capability = capabilities[capability_index]
				capability_name = constraint_name(capability)
				if (capability_name != requirement_name) continue
				capability_operator = constraint_operator(capability)
				capability_version = constraint_version(capability)
				if (operator == "") {
					print "candidate", "any", "-", "-"
				} else if (capability_operator == "=" &&
					capability_version != "") {
					print "candidate", operator, capability_version, expected
				}
			}
		}
		BEGIN { OFS = "\t" }
		FILENAME == ARGV[1] {
			if (FNR <= 2) next
			package_version[$1] = $2
			package_dependencies[$1] = $4
			package_provides[$1] = $5
			package_order[++package_count] = $1
			validation_version[++validation_version_count] = $2
			requirement_count = $4 == "" ? 0 : split($4, requirements, " ")
			for (requirement_index = 1;
				requirement_index <= requirement_count; requirement_index++) {
				requirement = requirements[requirement_index]
				if (!requirement_is_supported(requirement)) {
					generation_bad = 1
				} else if (constraint_operator(requirement) != "") {
					validation_version[++validation_version_count] = \
						constraint_version(requirement)
				}
			}
			capability_count = $5 == "" ? 0 : split($5, capabilities, " ")
			for (capability_index = 1;
				capability_index <= capability_count; capability_index++) {
				capability = capabilities[capability_index]
				if (!capability_is_canonical(capability)) {
					generation_bad = 1
				} else if (constraint_operator(capability) == "=") {
					validation_version[++validation_version_count] = \
						constraint_version(capability)
				}
			}
			next
		}
		FNR <= 2 { next }
		{
			direct_count = $4 == "" ? 0 : split($4, direct, " ")
			for (direct_index = 1; direct_index <= direct_count; direct_index++)
				adjacency[$1 SUBSEP direct_index] = direct[direct_index]
			adjacency_count[$1] = direct_count
		}
		END {
			if (generation_bad) exit 1
			for (validation_index = 1;
				validation_index <= validation_version_count; validation_index++)
				print "version", "-", validation_version[validation_index], "-"
			for (package_index = 1; package_index <= package_count; package_index++) {
				root = package_order[package_index]
				requirement_count = package_dependencies[root] == "" ? 0 : \
					split(package_dependencies[root], requirements, " ")
				for (requirement_index = 1;
					requirement_index <= requirement_count; requirement_index++) {
					requirement = requirements[requirement_index]
					if (requirement == "") continue
					if (substr(requirement, 1, 1) == "!") {
						requirement = substr(requirement, 2)
						if (requirement == "") exit 1
						print "negative", "-", "-", "-"
						for (target_index = 1;
							target_index <= package_count; target_index++)
							emit_candidate(requirement,
								package_order[target_index])
						print "negative-end", "-", "-", "-"
						continue
					}
					print "group", "-", "-", "-"
					for (direct_index = 1;
						direct_index <= adjacency_count[root]; direct_index++)
						emit_candidate(requirement,
							adjacency[root SUBSEP direct_index])
					print "end", "-", "-", "-"
				}
				for (direct_index = 1;
					direct_index <= adjacency_count[root]; direct_index++) {
					target = adjacency[root SUBSEP direct_index]
					print "group", "-", "-", "-"
					for (requirement_index = 1;
						requirement_index <= requirement_count; requirement_index++) {
						requirement = requirements[requirement_index]
						if (requirement == "" || substr(requirement, 1, 1) == "!")
							continue
						emit_candidate(requirement, target)
					}
					print "end", "-", "-", "-"
				}
			}
			print "complete", "-", "-", "-"
		}
	' "$baseline_artifact_work_dir/packages.tsv" \
		"$baseline_artifact_work_dir/package-closures.tsv" 2>/dev/null | (
		version_group_state=idle
		version_group_pass=false
		version_worklist_complete=false
		set --
		while IFS='	' read -r version_record version_operator \
			version_actual version_expected version_extra; do
			[ -z "$version_extra" ] || exit 1
			case $version_record in
				version)
					[ "$version_group_state" = idle ] && \
						[ "$version_operator:$version_expected" = '-:-' ] || exit 1
					case $version_actual in
						[0-9]*) ;;
						*) exit 1 ;;
					esac
					case $version_actual in
						*[!A-Za-z0-9._+~-]*) exit 1 ;;
					esac
					set -- "$@" "$version_actual"
					;;
				group)
					[ "$version_group_state" = idle ] && \
						[ "$version_operator:$version_actual:$version_expected" = '-:-:-' ] || \
						exit 1
					version_group_state=active
					version_group_pass=false
					;;
				negative)
					[ "$version_group_state" = idle ] && \
						[ "$version_operator:$version_actual:$version_expected" = '-:-:-' ] || \
						exit 1
					version_group_state=negative
					version_group_pass=false
					;;
				candidate)
					case $version_group_state in
						active|negative) ;;
						*) exit 1 ;;
					esac
					if [ "$version_operator:$version_actual:$version_expected" = 'any:-:-' ]; then
						version_group_pass=true
						continue
					fi
					case $version_operator in
						'='|'<'|'<='|'>'|'>=') ;;
						*) exit 1 ;;
					esac
					case $version_actual in
						[0-9]*) ;;
						*) exit 1 ;;
					esac
					case $version_actual in
						*[!A-Za-z0-9._+~-]*) exit 1 ;;
					esac
					case $version_expected in
						[0-9]*) ;;
						*) exit 1 ;;
					esac
					case $version_expected in
						*[!A-Za-z0-9._+~-]*) exit 1 ;;
					esac
					version_relation=$(
						"$baseline_apk_command" version -t -- \
							"$version_actual" "$version_expected" 2>/dev/null
					) || exit 1
					case $version_relation in
						'<'|'='|'>') ;;
						*) exit 1 ;;
					esac
					case $version_operator:$version_relation in
						'=:='|'<:<'|'<=:<'|'<=:='|'>:>'|'>=:>'|'>=:=')
							version_group_pass=true
							;;
					esac
					;;
				end)
					[ "$version_group_state" = active ] && \
						[ "$version_group_pass" = true ] && \
						[ "$version_operator:$version_actual:$version_expected" = '-:-:-' ] || \
						exit 1
					version_group_state=idle
					;;
				negative-end)
					[ "$version_group_state" = negative ] && \
						[ "$version_group_pass" = false ] && \
						[ "$version_operator:$version_actual:$version_expected" = '-:-:-' ] || \
						exit 1
					version_group_state=idle
					;;
				complete)
					[ "$version_group_state" = idle ] && \
						[ "$version_worklist_complete" = false ] && \
						[ "$version_operator:$version_actual:$version_expected" = '-:-:-' ] || \
						exit 1
					version_worklist_complete=true
					;;
				*) exit 1 ;;
			esac
		done
		[ "$version_group_state" = idle ] && \
			[ "$version_worklist_complete" = true ] && \
			[ "$#" -gt 0 ] && \
			"$baseline_apk_command" version -c -- "$@" >/dev/null 2>&1
	); then
		return 1
	fi
}

baseline_validate_processes_evidence() {
	baseline_expected_process_sampled=$(baseline_field_value process_sampled_count) || return 1
	baseline_expected_process_skipped=$(baseline_field_value process_skipped_count) || return 1
	baseline_expected_process_rss=$(baseline_field_value process_rss_sum_kib) || return 1
	baseline_expected_process_excluded=$(baseline_field_value process_excluded_count) || return 1
	baseline_expected_process_excluded_rss=$(baseline_field_value process_excluded_rss_sum_kib) || return 1
	awk -F '\t' \
		-v expected_sampled="$baseline_expected_process_sampled" \
		-v expected_skipped="$baseline_expected_process_skipped" \
		-v expected_rss="$baseline_expected_process_rss" \
		-v expected_excluded="$baseline_expected_process_excluded" \
		-v expected_excluded_rss="$baseline_expected_process_excluded_rss" '
		NR == 1 {
			if ($0 != "schema\tajo.baseline.processes.v2") bad = 1
			next
		}
		NR == 2 {
			if ($0 != "pid\tppid\tname\trss_kib\tdisposition\treason") bad = 1
			next
		}
		$1 ~ /^[0-9]+$/ && summary == 0 {
			if (NF != 6 || $1 < 1 || $3 !~ /^[ -~]+$/ || seen_pid[$1]++ ||
			    (previous_pid != "" && $1 <= previous_pid)) bad = 1
			else if ($5 == "sampled" &&
			    ($6 == "idle" || ($6 == "kernel_thread" && $4 ~ /^0$/)) &&
			    $2 ~ /^[0-9]+$/ && $4 ~ /^[0-9]+$/) {
				sampled++
				rss += $4
				sampled_pid[$1] = 1
			} else if ($5 == "excluded" &&
			    ($6 == "collector" || $6 == "session_ancestor") &&
			    $2 ~ /^[0-9]+$/ && $4 ~ /^[0-9]+$/) {
				excluded++
				excluded_rss += $4
				excluded_pid[$1] = 1
				excluded_parent[$1] = $2
				excluded_reason[$1] = $6
				if ($6 == "collector") {
					collector_count++
					collector_pid = $1
				}
			} else if ($5 == "skipped" && $6 == "unavailable" &&
			    ($2 == "unavailable" || $2 ~ /^[0-9]+$/) &&
			    ($4 == "unavailable" || $4 ~ /^[0-9]+$/) &&
			    ($2 == "unavailable" || $3 == "unavailable" ||
			     $4 == "unavailable")) {
				skipped++
			} else bad = 1
			previous_pid = $1
			next
		}
		$1 == "sampled_count" && summary == 0 {
			if (NF != 2 || $2 !~ /^[0-9]+$/ || $2 != sampled) bad = 1
			recorded_sampled = $2
			summary = 1
			next
		}
		$1 == "skipped_count" && summary == 1 {
			if (NF != 2 || $2 !~ /^[0-9]+$/ || $2 != skipped) bad = 1
			recorded_skipped = $2
			summary = 2
			next
		}
		$1 == "rss_sum_kib" && summary == 2 {
			if (NF != 2 || $2 !~ /^[0-9]+$/ || $2 != rss) bad = 1
			recorded_rss = $2
			summary = 3
			next
		}
		$1 == "excluded_count" && summary == 3 {
			if (NF != 2 || $2 !~ /^[0-9]+$/ || $2 != excluded) bad = 1
			recorded_excluded = $2
			summary = 4
			next
		}
		$1 == "excluded_rss_sum_kib" && summary == 4 {
			if (NF != 2 || $2 !~ /^[0-9]+$/ || $2 != excluded_rss) bad = 1
			recorded_excluded_rss = $2
			summary = 5
			next
		}
		{ bad = 1 }
		END {
			if (collector_count != 1) bad = 1
			ancestry = excluded_parent[collector_pid]
			ancestry_count = 1
			while (ancestry in excluded_pid) {
				if (excluded_reason[ancestry] != "session_ancestor" ||
				    ancestry_seen[ancestry]++) {
					bad = 1
					break
				}
				ancestry_count++
				ancestry = excluded_parent[ancestry]
			}
			if (ancestry_count != excluded ||
			    (ancestry > 1 && !(ancestry in sampled_pid))) bad = 1
			if (bad || summary != 5 || sampled < 1 || excluded < 1 ||
			    recorded_sampled != expected_sampled ||
			    recorded_skipped != expected_skipped || skipped != expected_skipped ||
			    recorded_rss != expected_rss ||
			    recorded_excluded != expected_excluded ||
			    recorded_excluded_rss != expected_excluded_rss) exit 1
		}
	' "$baseline_artifact_work_dir/processes.tsv" >/dev/null 2>&1
}

baseline_validate_services_evidence() {
	baseline_expected_runlevel_links=$(baseline_field_value openrc_runlevel_link_count) || return 1
	baseline_expected_enabled_services=$(baseline_field_value openrc_enabled_service_count) || return 1
	baseline_expected_started_services=$(baseline_field_value openrc_started_service_count) || return 1
	baseline_expected_nginx_active=$(baseline_field_value nginx_active) || return 1
	baseline_expected_nginx_probe=$(baseline_field_value nginx_probe_status) || return 1
	awk -F '\t' \
		-v expected_links="$baseline_expected_runlevel_links" \
		-v expected_enabled="$baseline_expected_enabled_services" \
		-v expected_started="$baseline_expected_started_services" \
		-v nginx_active="$baseline_expected_nginx_active" \
		-v nginx_probe="$baseline_expected_nginx_probe" '
		NR == 1 {
			if ($0 != "schema\tajo.baseline.services.v1") bad = 1
			next
		}
		NR == 2 {
			if ($0 != "runlevel\tservice\tenabled\tstarted") bad = 1
			next
		}
		$1 == "runlevel_link_count" && summary == 0 {
			if (NF != 2 || $2 !~ /^[0-9]+$/ || $2 != links) bad = 1
			recorded_links = $2
			summary = 1
			next
		}
		$1 == "enabled_service_count" && summary == 1 {
			if (NF != 2 || $2 !~ /^[0-9]+$/ || $2 != enabled) bad = 1
			recorded_enabled = $2
			summary = 2
			next
		}
		$1 == "started_service_count" && summary == 2 {
			if (NF != 2 || $2 !~ /^[0-9]+$/ || $2 != started) bad = 1
			recorded_started = $2
			summary = 3
			next
		}
		summary == 0 {
			link_key = $1 "\t" $2
			if (NF != 4 || $1 !~ /^[A-Za-z0-9][A-Za-z0-9_.:-]*$/ ||
			    $2 !~ /^[A-Za-z0-9][A-Za-z0-9_.:-]*$/ ||
			    ($3 != "true" && $3 != "false") ||
			    ($4 != "true" && $4 != "false") ||
			    ($3 == "false" && $4 != "false") || seen_link[link_key]++) {
				bad = 1
				next
			}
			links++
			if ($3 == "true") {
				if (!($2 in enabled_service)) {
					enabled_service[$2] = 1
					service_started[$2] = $4
					enabled++
					if ($4 == "true") started++
				} else if (service_started[$2] != $4) {
					bad = 1
				}
			}
			if ($2 == "nginx" && $3 == "true" && $4 == "true") nginx_started = 1
			next
		}
		{ bad = 1 }
		END {
			if (bad || summary != 3 || links < 1 || enabled < 1 ||
			    recorded_links != expected_links ||
			    recorded_enabled != expected_enabled ||
			    recorded_started != expected_started) exit 1
			if (nginx_started && (nginx_active != "true" || nginx_probe != "pass")) exit 1
			if (nginx_active == "true" && !nginx_started) exit 1
			if (nginx_active == "false" && nginx_started) exit 1
		}
	' "$baseline_artifact_work_dir/services.tsv" >/dev/null 2>&1
}

baseline_validate_workload_evidence() {
	baseline_expected_reference=$(baseline_field_value container_reference) || return 1
	baseline_expected_digest=$(baseline_field_value container_digest) || return 1
	baseline_expected_resolved=$(baseline_field_value container_resolved_digest) || return 1
	baseline_expected_pull_timeout=$(baseline_field_value podman_pull_timeout_seconds) || return 1
	baseline_expected_pull_status=$(baseline_field_value podman_pull_status) || return 1
	baseline_expected_pull_duration=$(baseline_field_value podman_pull_duration_ms) || return 1
	baseline_expected_start_timeout=$(baseline_field_value podman_start_timeout_seconds) || return 1
	baseline_expected_start_status=$(baseline_field_value podman_start_status) || return 1
	baseline_expected_start_duration=$(baseline_field_value podman_start_duration_ms) || return 1
	awk -F '\t' \
		-v reference="$baseline_expected_reference" \
		-v digest="$baseline_expected_digest" \
		-v resolved="$baseline_expected_resolved" \
		-v pull_timeout="$baseline_expected_pull_timeout" \
		-v pull_status="$baseline_expected_pull_status" \
		-v pull_duration="$baseline_expected_pull_duration" \
		-v start_timeout="$baseline_expected_start_timeout" \
		-v start_status="$baseline_expected_start_status" \
		-v start_duration="$baseline_expected_start_duration" '
		NF != 2 { bad = 1 }
		NR == 1 && ($1 != "schema" || $2 != "ajo.baseline.workload.v1") { bad = 1 }
		NR == 2 && ($1 != "reference" || $2 != reference) { bad = 1 }
		NR == 3 && ($1 != "expected_digest" || $2 != digest) { bad = 1 }
		NR == 4 && ($1 != "resolved_digest" || $2 != resolved) { bad = 1 }
		NR == 5 && ($1 != "pull_timeout_seconds" || $2 != pull_timeout) { bad = 1 }
		NR == 6 && ($1 != "pull_status" || $2 != pull_status) { bad = 1 }
		NR == 7 && ($1 != "pull_duration_ms" || $2 != pull_duration) { bad = 1 }
		NR == 8 && ($1 != "start_timeout_seconds" || $2 != start_timeout) { bad = 1 }
		NR == 9 && ($1 != "start_status" || $2 != start_status) { bad = 1 }
		NR == 10 && ($1 != "start_duration_ms" || $2 != start_duration) { bad = 1 }
		END { if (bad || NR != 10) exit 1 }
	' "$baseline_artifact_work_dir/workload.tsv" >/dev/null 2>&1
}

baseline_validate_nginx_evidence() {
	baseline_expected_nginx_active=$(baseline_field_value nginx_active) || return 1
	baseline_expected_nginx_probe=$(baseline_field_value nginx_probe_status) || return 1
	baseline_expected_nginx_requests=$(baseline_field_value nginx_requests) || return 1
	baseline_expected_nginx_timeout=$(baseline_field_value nginx_timeout_seconds) || return 1
	baseline_expected_nginx_total=$(baseline_field_value nginx_total_ms) || return 1
	baseline_expected_nginx_mean=$(baseline_field_value nginx_mean_us) || return 1
	baseline_expected_nginx_rate=$(baseline_field_value nginx_requests_per_second) || return 1
	awk -F '\t' \
		-v active="$baseline_expected_nginx_active" \
		-v probe="$baseline_expected_nginx_probe" \
		-v requests="$baseline_expected_nginx_requests" \
		-v timeout="$baseline_expected_nginx_timeout" \
		-v total="$baseline_expected_nginx_total" \
		-v mean="$baseline_expected_nginx_mean" \
		-v rate="$baseline_expected_nginx_rate" '
		NF != 2 { bad = 1 }
		NR == 1 && ($1 != "schema" || $2 != "ajo.baseline.nginx.v1") { bad = 1 }
		NR == 2 && ($1 != "measurement_point" || $2 != "post_workload") { bad = 1 }
		NR == 3 && ($1 != "client" || $2 != "busybox-wget") { bad = 1 }
		NR == 4 && ($1 != "protocol" || $2 != "http/1.1") { bad = 1 }
		NR == 5 && ($1 != "concurrency" || $2 != "1") { bad = 1 }
		NR == 6 && ($1 != "timeout_seconds" || $2 != timeout) { bad = 1 }
		NR == 7 && ($1 != "active" || $2 != active) { bad = 1 }
		NR == 8 && ($1 != "probe_status" || $2 != probe) { bad = 1 }
		NR == 9 && ($1 != "requests" || $2 != requests) { bad = 1 }
		NR == 10 && ($1 != "total_ms" || $2 != total) { bad = 1 }
		NR == 11 && ($1 != "mean_us" || $2 != mean) { bad = 1 }
		NR == 12 && ($1 != "requests_per_second" || $2 != rate) { bad = 1 }
		END {
			if (bad || NR != 12 || timeout !~ /^[0-9]+$/ || timeout < 1) exit 1
			if (active == "true") {
				if (probe != "pass" || requests !~ /^[0-9]+$/ || requests < 1 ||
				    total !~ /^[0-9]+$/ || total < 1 || mean !~ /^[0-9]+$/ ||
				    rate !~ /^[0-9]+$/ || mean != int(total * 1000 / requests) ||
				    rate != int(requests * 1000 / total)) exit 1
			} else if (active == "false") {
				if (probe != "skipped" || requests != "0" || total != "not_measured" ||
				    mean != "not_measured" || rate != "not_measured") exit 1
			} else exit 1
		}
	' "$baseline_artifact_work_dir/nginx.tsv" >/dev/null 2>&1
}

baseline_validate_nginx_timing() {
	baseline_timing_active=$(baseline_field_value nginx_active) || return 1
	if [ "$baseline_timing_active" = false ]; then
		[ ! -e "$baseline_artifact_work_dir/nginx-time.txt" ]
		return
	fi
	baseline_expected_nginx_total=$(baseline_field_value nginx_total_ms) || return 1
	awk -v expected_total="$baseline_expected_nginx_total" '
		function seconds_to_ms(value, part, fraction) {
			split(value, part, ".")
			fraction = part[2] "000"
			return (part[1] * 1000) + substr(fraction, 1, 3)
		}
		NF != 2 || ($1 != "real" && $1 != "user" && $1 != "sys") ||
			$2 !~ /^[0-9]+([.][0-9]+)?$/ || seen[$1]++ { bad = 1; next }
		$1 == "real" { real_ms = seconds_to_ms($2) }
		END {
			if (bad || NR != 3 || !seen["real"] || !seen["user"] || !seen["sys"] ||
			    expected_total !~ /^[0-9]+$/ || real_ms != expected_total) exit 1
		}
	' "$baseline_artifact_work_dir/nginx-time.txt" >/dev/null 2>&1
}

baseline_validate_world_evidence() {
	awk '
		$0 == "" || $0 !~ /^[^[:space:]]+$/ || seen[$0]++ { bad = 1 }
		{ count++ }
		END { if (bad || count < 1) exit 1 }
	' "$baseline_artifact_work_dir/world.txt" >/dev/null 2>&1
}

baseline_validate_build_resource_evidence() {
	for baseline_resource_file in \
		build-resources-before.tsv build-resources-after.tsv; do
		awk -F '\t' '
			NR == 1 {
				if ($1 != "schema" || $2 != "ajo.baseline.build-resources.v2" || NF != 2) bad = 1
				next
			}
			NR == 2 {
				if ($1 != "kind" || $2 != "identifier" || $3 != "value" || NF != 3) bad = 1
				next
			}
			{
				row = $1 "\t" $2 "\t" $3
				resource = $1 "\t" $2
				if (NF != 3 || $2 !~ /^[^[:space:]]+$/ || $3 !~ /^[^[:space:]]+$/ ||
				    ($1 != "nbd" && $1 != "mount" && $1 != "entry") ||
				    seen[row]++ || seen_resource[resource]++) bad = 1
				if ($1 == "nbd" &&
				    ($2 !~ /^\/dev\/nbd[0-9]+$/ || $3 !~ /^[1-9][0-9]*:[1-9][0-9]*$/)) bad = 1
				if ($1 == "mount" &&
				    ($2 !~ /^[0-9]+:\/tmp\/make[.][^[:space:]]+(\/[^[:space:]]+)*$/ ||
				     $3 !~ /^[0-9]+:[0-9]+$/)) bad = 1
				if ($1 == "entry" &&
				    ($2 !~ /^\/tmp\/(make|tmp)[.][^[:space:]\/]+$/ ||
				     $3 !~ /^(directory|regular|symlink|other):[0-9]+:[0-9]+$/)) bad = 1
			}
			END { if (bad || NR < 2) exit 1 }
		' "$baseline_artifact_work_dir/$baseline_resource_file" >/dev/null 2>&1 || return 1
	done
	cmp "$baseline_artifact_work_dir/build-resources-before.tsv" \
		"$baseline_artifact_work_dir/build-resources-after.tsv" >/dev/null 2>&1
}


baseline_validate_checksums() {
	baseline_checksum_scope=${1:-staging}
	case $baseline_checksum_scope in
		staging|published) ;;
		*)
			baseline_artifact_error 'baseline checksum validation scope is invalid'
			return 1
			;;
	esac
	awk '
		{
			digest = substr($0, 1, 64)
			separator = substr($0, 65, 2)
			filename = substr($0, 67)
			if (length($0) < 67 || length(digest) != 64 ||
			    digest !~ /^[0-9a-f]+$/ ||
			    (separator != "  " && separator != " *") ||
			    filename !~ /^[a-z0-9][a-z0-9._-]*$/ ||
			    filename == "checksums.sha256" || filename == "commit.tsv" ||
			    seen[filename]++) bad = 1
			count++
		}
		END { if (bad || count < 1) exit 1 }
	' "$baseline_artifact_work_dir/checksums.sha256" >/dev/null 2>&1 || {
		baseline_artifact_error 'baseline checksum index is invalid'
		return 1
	}

	baseline_checksum_file_count=0
	for baseline_checksum_path in \
		"$baseline_artifact_work_dir"/* \
		"$baseline_artifact_work_dir"/.[!.]* \
		"$baseline_artifact_work_dir"/..?*; do
		[ -e "$baseline_checksum_path" ] || [ -L "$baseline_checksum_path" ] || continue
		if [ ! -f "$baseline_checksum_path" ] || [ -L "$baseline_checksum_path" ]; then
			baseline_artifact_error 'baseline evidence contains a non-regular file'
			return 1
		fi
		baseline_checksum_name=${baseline_checksum_path##*/}
		case $baseline_checksum_name in
			checksums.sha256) continue ;;
			commit.tsv)
				if [ "$baseline_checksum_scope" = published ]; then
					continue
				fi
				baseline_artifact_error 'baseline staging evidence contains a commit marker'
				return 1
				;;
			.*)
				baseline_artifact_error 'baseline evidence contains a hidden file'
				return 1
				;;
		esac
		awk -v expected="$baseline_checksum_name" '
			{
				filename = $2
				sub(/^\*/, "", filename)
			}
			filename == expected { count++ }
			END { if (count != 1) exit 1 }
		' "$baseline_artifact_work_dir/checksums.sha256" >/dev/null 2>&1 || {
			baseline_artifact_error 'baseline evidence has no unique checksum entry'
			return 1
		}
		baseline_checksum_file_count=$((baseline_checksum_file_count + 1))
	done
	baseline_checksum_entry_count=$(awk 'END { print NR + 0 }' \
		"$baseline_artifact_work_dir/checksums.sha256" 2>/dev/null) || return 1
	[ "$baseline_checksum_entry_count" -eq "$baseline_checksum_file_count" ] 2>/dev/null || {
		baseline_artifact_error 'baseline checksum count does not match evidence files'
		return 1
	}
	if ! (CDPATH='' cd -- "$baseline_artifact_work_dir" && \
		sha256sum -c checksums.sha256 >/dev/null 2>&1); then
		baseline_artifact_error 'baseline checksum content verification failed'
		return 1
	fi
}

baseline_complete_required_file_names='
artifact.tsv build.log build-resources-after.tsv build-resources-before.tsv
builder-host.txt builder.tsv budgets.tsv checksums.sha256
filesystem.tsv host.txt metadata.log nginx.tsv package-closures.tsv packages.tsv processes.tsv
qemu.log repository-check.log services.tsv workload.tsv world.txt'

baseline_complete_optional_file_names='
filesystem.stderr host.stderr nginx-service-status.stderr nginx-service-status.txt
nginx-time.txt package-closures.stderr packages.stderr podman-pull.stderr
podman-pull.txt podman-start.stderr podman-start.txt processes.stderr
repository-check.stderr services.stderr world.stderr'

validate_complete_baseline_artifact() {
	baseline_complete_checksum_scope=${1:-staging}
	case $baseline_complete_checksum_scope in
		staging|published) ;;
		*)
			baseline_artifact_error 'complete baseline validation scope is invalid'
			return 1
			;;
	esac
baseline_required_keys='
schema captured_at_unix source_commit source_tree source_snapshot_status
source_tree_status source_cleanup_status provider memory_mib cpu_count
qemu_machine qemu_acceleration builder_metrics_status builder_kernel_release
builder_alpine_release builder_qemu_version builder_apk_version
repository_gate_status builder_tools_status build_status build_duration_ms
build_output_discovery_status
artifact_status artifact_source_encoding artifact_source_bytes
artifact_source_sha256 artifact_qcow2_bytes artifact_qcow2_allocated_bytes
artifact_qcow2_virtual_bytes artifact_qcow2_sha256 artifact_evidence_status
build_output_publication_status build_output_integrity_status
metadata_status test_image_status qemu_start_status ssh_status
ssh_ready_duration_ms bootstrap_status bootstrap_ready_duration_ms bootstrap_semantics
guest_inventory_status guest_measurement_point guest_quiescence_seconds guest_memory_total_kib
filesystem_total_kib
filesystem_used_kib filesystem_available_kib filesystem_reserved_kib
package_count package_installed_bytes process_sampled_count
process_skipped_count process_rss_sum_kib process_excluded_count
process_excluded_rss_sum_kib openrc_runlevel_link_count
openrc_enabled_service_count openrc_started_service_count podman_pull_status
podman_pull_timeout_seconds podman_pull_duration_ms podman_start_status
podman_start_timeout_seconds podman_start_duration_ms
container_reference container_digest container_resolved_digest nginx_active
nginx_probe_status nginx_requests nginx_timeout_seconds nginx_total_ms nginx_mean_us
nginx_requests_per_second nginx_evidence_status evidence_validation_status
budget_profile budget_status qemu_stop_status
metadata_stop_status metadata_network_cleanup_status test_session_cleanup_status
failure_stage failed_checks result'
	baseline_required_count=0
	for baseline_required_key in $baseline_required_keys; do
		if ! baseline_field_value "$baseline_required_key" >/dev/null; then
			baseline_artifact_error "complete baseline is missing field: $baseline_required_key"
			return 1
		fi
		baseline_required_count=$((baseline_required_count + 1))
	done
	baseline_manifest_count=$(awk 'END { print NR + 0 }' \
		"$baseline_artifact_work_dir/manifest.tsv" 2>/dev/null) || return 1
	[ "$baseline_manifest_count" -eq "$baseline_required_count" ] 2>/dev/null || {
		baseline_artifact_error 'complete baseline manifest has unknown fields'
		return 1
	}
	[ "$(baseline_field_value schema)" = ajo.baseline.digitalocean.v2 ] || {
		baseline_artifact_error 'complete baseline has an unexpected schema'
		return 1
	}
	[ "$(baseline_field_value failure_stage)" = none ] || {
		baseline_artifact_error 'complete baseline records a failure stage'
		return 1
	}
	[ -z "$(baseline_field_value failed_checks)" ] || {
		baseline_artifact_error 'complete baseline records failed checks'
		return 1
	}
	[ "$(baseline_field_value result)" = pass ] || {
		baseline_artifact_error 'complete baseline does not record a passing result'
		return 1
	}
	if [ "$(baseline_field_value provider)" != digitalocean ] || \
		[ "$(baseline_field_value memory_mib)" != 512 ] || \
		[ "$(baseline_field_value cpu_count)" != 1 ] || \
		[ "$(baseline_field_value qemu_machine)" != q35 ]; then
		baseline_artifact_error 'complete baseline has an unexpected execution profile'
		return 1
	fi
	case $(baseline_field_value qemu_acceleration) in
		kvm|tcg) ;;
		*)
			baseline_artifact_error 'complete baseline has invalid QEMU acceleration'
			return 1
			;;
	esac
	[ "$(baseline_field_value artifact_source_encoding)" = bzip2 ] || {
		baseline_artifact_error 'complete baseline has an unexpected source encoding'
		return 1
	}
	[ "$(baseline_field_value bootstrap_semantics)" = \
		first_post_ssh_observation_of_marker ] || {
		baseline_artifact_error 'complete baseline has unexpected bootstrap semantics'
		return 1
	}
	[ "$(baseline_field_value guest_measurement_point)" = \
		idle_pre_workload_after_quiescence ] || {
		baseline_artifact_error 'complete baseline has unexpected guest measurement semantics'
		return 1
	}
	baseline_commit=$(baseline_field_value source_commit) || return 1
	printf '%s\n' "$baseline_commit" | grep -Eq '^[0-9a-f]{40}([0-9a-f]{24})?$' || {
		baseline_artifact_error 'complete baseline has an invalid source commit'
		return 1
	}
	baseline_tree=$(baseline_field_value source_tree) || return 1
	printf '%s\n' "$baseline_tree" | grep -Eq '^[0-9a-f]{40}([0-9a-f]{24})?$' || {
		baseline_artifact_error 'complete baseline has an invalid source tree'
		return 1
	}
	[ "${#baseline_tree}" -eq "${#baseline_commit}" ] || {
		baseline_artifact_error 'complete baseline source object formats disagree'
		return 1
	}
	baseline_pass_status_keys='
source_snapshot_status source_tree_status source_cleanup_status
repository_gate_status builder_metrics_status builder_tools_status build_status
build_output_discovery_status
artifact_status artifact_evidence_status metadata_status test_image_status
build_output_publication_status build_output_integrity_status
qemu_start_status ssh_status bootstrap_status guest_inventory_status
podman_pull_status podman_start_status nginx_evidence_status evidence_validation_status
budget_status qemu_stop_status
metadata_stop_status metadata_network_cleanup_status test_session_cleanup_status'
	for baseline_pass_status_key in $baseline_pass_status_keys; do
		[ "$(baseline_field_value "$baseline_pass_status_key")" = pass ] || {
			baseline_artifact_error "complete baseline has a non-passing check: $baseline_pass_status_key"
			return 1
		}
	done
	baseline_nginx_active=$(baseline_field_value nginx_active) || return 1
	baseline_nginx_probe=$(baseline_field_value nginx_probe_status) || return 1
	case $baseline_nginx_active:$baseline_nginx_probe in
		true:pass|false:skipped) ;;
		*)
			baseline_artifact_error 'complete baseline has inconsistent nginx evidence'
			return 1
			;;
	esac
	if [ "$baseline_nginx_active" = true ] && \
		[ ! -s "$baseline_artifact_work_dir/nginx-time.txt" ]; then
		baseline_artifact_error 'complete active nginx baseline is missing timing evidence'
		return 1
	fi
baseline_numeric_keys='
captured_at_unix build_duration_ms artifact_source_bytes
artifact_qcow2_bytes artifact_qcow2_allocated_bytes artifact_qcow2_virtual_bytes
ssh_ready_duration_ms bootstrap_ready_duration_ms guest_quiescence_seconds guest_memory_total_kib
filesystem_total_kib
filesystem_used_kib filesystem_available_kib filesystem_reserved_kib
package_count package_installed_bytes process_sampled_count process_skipped_count
process_rss_sum_kib process_excluded_count process_excluded_rss_sum_kib
openrc_runlevel_link_count openrc_enabled_service_count
openrc_started_service_count podman_pull_duration_ms
podman_pull_timeout_seconds podman_start_duration_ms podman_start_timeout_seconds
nginx_requests nginx_timeout_seconds'
	if [ "$baseline_nginx_active" = true ]; then
		baseline_numeric_keys="$baseline_numeric_keys nginx_total_ms nginx_mean_us nginx_requests_per_second"
	fi
	for baseline_numeric_key in $baseline_numeric_keys; do
		baseline_numeric_value=$(baseline_field_value "$baseline_numeric_key") || return 1
		baseline_is_uint "$baseline_numeric_value" || {
			baseline_artifact_error "complete baseline has an invalid integer: $baseline_numeric_key"
			return 1
		}
	done
	for baseline_positive_key in filesystem_total_kib package_count \
		package_installed_bytes process_sampled_count process_excluded_count \
		guest_quiescence_seconds openrc_runlevel_link_count \
		openrc_enabled_service_count podman_pull_timeout_seconds \
		podman_start_timeout_seconds nginx_timeout_seconds; do
		baseline_positive_value=$(baseline_field_value "$baseline_positive_key") || return 1
		[ "$baseline_positive_value" -gt 0 ] 2>/dev/null || {
			baseline_artifact_error "complete baseline requires a positive count: $baseline_positive_key"
			return 1
		}
	done
	[ "$(baseline_field_value process_skipped_count)" -eq 0 ] 2>/dev/null || {
		baseline_artifact_error 'complete baseline contains skipped process rows'
		return 1
	}
	if [ "$baseline_nginx_active" = true ]; then
		[ "$(baseline_field_value nginx_requests)" -gt 0 ] 2>/dev/null || {
			baseline_artifact_error 'complete active nginx baseline requires requests'
			return 1
		}
	else
		[ "$(baseline_field_value nginx_requests)" -eq 0 ] 2>/dev/null || {
			baseline_artifact_error 'complete inactive nginx baseline records requests'
			return 1
		}
	fi
	for baseline_positive_key in artifact_source_bytes artifact_qcow2_bytes artifact_qcow2_allocated_bytes artifact_qcow2_virtual_bytes; do
		baseline_positive_value=$(baseline_field_value "$baseline_positive_key") || return 1
		[ "$baseline_positive_value" -gt 0 ] 2>/dev/null || {
			baseline_artifact_error "complete baseline requires a positive size: $baseline_positive_key"
			return 1
		}
	done
	baseline_source_digest=$(baseline_field_value artifact_source_sha256) || return 1
	baseline_qcow2_digest=$(baseline_field_value artifact_qcow2_sha256) || return 1
	baseline_expected_container_digest=$(baseline_field_value container_digest) || return 1
	baseline_resolved_container_digest=$(baseline_field_value container_resolved_digest) || return 1
	[ "$baseline_expected_container_digest" = "$baseline_resolved_container_digest" ] || {
		baseline_artifact_error 'complete baseline resolved an unexpected container digest'
		return 1
	}
	for baseline_digest in \
		"$baseline_source_digest" \
		"$baseline_qcow2_digest" \
		"$baseline_expected_container_digest" \
		"$baseline_resolved_container_digest"; do
		case $baseline_digest in
			sha256:*) baseline_digest_value=${baseline_digest#sha256:} ;;
			*) baseline_digest_value=$baseline_digest ;;
		esac
		printf '%s\n' "$baseline_digest_value" | \
			grep -Eq '^[0-9a-f]{64}$' || {
			baseline_artifact_error 'complete baseline has an invalid digest'
			return 1
		}
	done
	baseline_container_reference=$(baseline_field_value container_reference) || return 1
	case $baseline_container_reference in
		*"@$baseline_expected_container_digest") ;;
		*)
			baseline_artifact_error 'complete baseline container reference is not digest pinned'
			return 1
			;;
	esac

	baseline_required_files=$baseline_complete_required_file_names
	for baseline_required_file in $baseline_required_files; do
		[ -s "$baseline_artifact_work_dir/$baseline_required_file" ] || {
			baseline_artifact_error "complete baseline is missing evidence: $baseline_required_file"
			return 1
		}
	done
baseline_text_schema_files='
builder-host.txt:ajo.metrics.host.v2
host.txt:ajo.metrics.host.v2'
	for baseline_schema_entry in $baseline_text_schema_files; do
		baseline_schema_file=${baseline_schema_entry%%:*}
		baseline_expected_schema=${baseline_schema_entry#*:}
		baseline_has_schema "$baseline_schema_file" "$baseline_expected_schema" text || {
			baseline_artifact_error "complete baseline has invalid evidence schema: $baseline_schema_file"
			return 1
		}
	done
	baseline_schema_files='
artifact.tsv:ajo.baseline.artifact.v1
build-resources-after.tsv:ajo.baseline.build-resources.v2
build-resources-before.tsv:ajo.baseline.build-resources.v2
builder.tsv:ajo.baseline.builder.v1
budgets.tsv:ajo.baseline.budgets.v1
filesystem.tsv:ajo.baseline.filesystem.v1
nginx.tsv:ajo.baseline.nginx.v1
package-closures.tsv:ajo.baseline.package-closures.v1
packages.tsv:ajo.baseline.packages.v1
processes.tsv:ajo.baseline.processes.v2
services.tsv:ajo.baseline.services.v1
workload.tsv:ajo.baseline.workload.v1'
	for baseline_schema_entry in $baseline_schema_files; do
		baseline_schema_file=${baseline_schema_entry%%:*}
		baseline_expected_schema=${baseline_schema_entry#*:}
		baseline_has_schema "$baseline_schema_file" "$baseline_expected_schema" || {
			baseline_artifact_error "complete baseline has invalid evidence schema: $baseline_schema_file"
			return 1
		}
		done
	baseline_validate_host_text builder-host.txt || {
		baseline_artifact_error 'complete baseline has invalid builder host evidence'
		return 1
	}
	baseline_validate_host_text host.txt || {
		baseline_artifact_error 'complete baseline has invalid guest host evidence'
		return 1
	}
	baseline_configured_memory_mib=$(baseline_field_value memory_mib) || return 1
	baseline_configured_memory_kib=$((baseline_configured_memory_mib * 1024))
	baseline_minimum_memory_kib=$((baseline_configured_memory_kib * 7 / 8))
	baseline_observed_memory_kib=$(baseline_text_field_value \
		host.txt memory_total_kib) || return 1
	[ "$(baseline_text_field_value host.txt cpu_logical_count)" = \
		"$(baseline_field_value cpu_count)" ] &&
		[ "$baseline_observed_memory_kib" = \
		"$(baseline_field_value guest_memory_total_kib)" ] &&
		[ "$baseline_observed_memory_kib" -ge "$baseline_minimum_memory_kib" ] 2>/dev/null &&
		[ "$baseline_observed_memory_kib" -le "$baseline_configured_memory_kib" ] 2>/dev/null &&
		[ "$(baseline_text_field_value host.txt root_total_kib)" = \
		"$(baseline_field_value filesystem_total_kib)" ] &&
		[ "$(baseline_text_field_value host.txt apk_installed_packages)" = \
		"$(baseline_field_value package_count)" ] &&
		[ "$(baseline_text_field_value host.txt openrc_runlevel_links)" = \
		"$(baseline_field_value openrc_runlevel_link_count)" ] || {
			baseline_artifact_error 'complete baseline guest host evidence disagrees with inventory'
			return 1
		}
	baseline_validate_artifact_evidence || {
		baseline_artifact_error 'complete baseline artifact evidence is inconsistent'
		return 1
	}
	baseline_validate_build_resource_evidence || {
		baseline_artifact_error 'complete baseline build resource evidence is inconsistent'
		return 1
	}
	baseline_validate_builder_evidence || {
		baseline_artifact_error 'complete baseline builder evidence is inconsistent'
		return 1
	}
	baseline_validate_filesystem_evidence || {
		baseline_artifact_error 'complete baseline filesystem evidence is inconsistent'
		return 1
	}
	baseline_validate_package_closures_evidence || {
		baseline_artifact_error 'complete baseline package closure evidence is inconsistent'
		return 1
	}
	baseline_validate_packages_evidence || {
		baseline_artifact_error 'complete baseline package evidence is inconsistent'
		return 1
	}
	baseline_validate_processes_evidence || {
		baseline_artifact_error 'complete baseline process evidence is inconsistent'
		return 1
	}
	baseline_validate_services_evidence || {
		baseline_artifact_error 'complete baseline service evidence is inconsistent'
		return 1
	}
	baseline_validate_workload_evidence || {
		baseline_artifact_error 'complete baseline workload evidence is inconsistent'
		return 1
	}
	baseline_validate_nginx_evidence || {
		baseline_artifact_error 'complete baseline nginx evidence is inconsistent'
		return 1
	}
	baseline_validate_nginx_timing || {
		baseline_artifact_error 'complete baseline nginx timing evidence is inconsistent'
		return 1
	}
	baseline_validate_budget_evidence || {
		baseline_artifact_error 'complete baseline budget evidence is inconsistent'
		return 1
	}
	baseline_validate_world_evidence || {
		baseline_artifact_error 'complete baseline world evidence is invalid'
		return 1
	}
	if ! baseline_validate_checksums "$baseline_complete_checksum_scope"; then
		baseline_artifact_error 'complete baseline evidence checksums do not verify'
		return 1
	fi
}

baseline_published_pass_entry_is_known() {
	baseline_published_candidate=${1:-}
	for baseline_published_known_entry in \
		$baseline_complete_required_file_names \
		$baseline_complete_optional_file_names commit.tsv manifest.tsv; do
		[ "$baseline_published_candidate" != "$baseline_published_known_entry" ] || \
			return 0
	done
	return 1
}

baseline_published_entries_snapshot() {
	baseline_published_snapshot_dir=$1
	baseline_published_snapshot_result=$2
	baseline_published_has_manifest=false
	baseline_published_has_checksums=false
	baseline_published_has_commit=false
	for baseline_published_hidden in \
		"$baseline_published_snapshot_dir"/.[!.]* \
		"$baseline_published_snapshot_dir"/..?*; do
		if [ -e "$baseline_published_hidden" ] || [ -L "$baseline_published_hidden" ]; then
			baseline_artifact_error 'published baseline contains a hidden entry'
			return 1
		fi
	done
	for baseline_published_path in "$baseline_published_snapshot_dir"/*; do
		[ -e "$baseline_published_path" ] || \
			[ -L "$baseline_published_path" ] || continue
		baseline_published_name=${baseline_published_path##*/}
		baseline_artifact_name_is_valid "$baseline_published_name" || {
			baseline_artifact_error 'published baseline contains an invalid entry name'
			return 1
		}
		case $baseline_published_name in
			tmp|tmp.*|*.tmp|*.tmp.*)
				baseline_artifact_error 'published baseline contains a temporary entry'
				return 1
				;;
		esac
		if [ "$baseline_published_snapshot_result" = pass ] && \
			! baseline_published_pass_entry_is_known "$baseline_published_name"; then
			baseline_artifact_error 'published passing baseline contains an unexpected entry'
			return 1
		fi
		baseline_published_file_identity=$(baseline_artifact_file_identity \
			"$baseline_published_path") || {
			baseline_artifact_error 'published baseline entry is not a regular file'
			return 1
		}
		baseline_published_file_sha256=$(baseline_artifact_sha256 \
			"$baseline_published_path") || {
			baseline_artifact_error 'cannot hash published baseline entry'
			return 1
		}
		case $baseline_published_name in
			manifest.tsv) baseline_published_has_manifest=true ;;
			checksums.sha256) baseline_published_has_checksums=true ;;
			commit.tsv) baseline_published_has_commit=true ;;
		esac
		printf '%s\t%s\t%s\n' "$baseline_published_name" \
			"$baseline_published_file_identity" "$baseline_published_file_sha256"
	done
	if [ "$baseline_published_has_manifest" != true ] || \
		[ "$baseline_published_has_checksums" != true ] || \
		[ "$baseline_published_has_commit" != true ]; then
		baseline_artifact_error 'published baseline is missing a required control file'
		return 1
	fi
}

baseline_validate_published_commit() {
	baseline_published_commit_result=$1
	baseline_published_checksums_sha256=$(baseline_artifact_sha256 \
		"$baseline_artifact_work_dir/checksums.sha256") || {
		baseline_artifact_error 'cannot hash published baseline checksums'
		return 1
	}
	awk -F '\t' \
		-v expected_result="$baseline_published_commit_result" \
		-v expected_checksums="$baseline_published_checksums_sha256" '
		NR == 1 {
			if (NF != 2 || $1 != "schema" ||
			    $2 != "ajo.baseline.commit.v1") invalid = 1
			next
		}
		NR == 2 {
			if (NF != 2 || $1 != "result" || $2 != expected_result) invalid = 1
			next
		}
		NR == 3 {
			if (NF != 2 || $1 != "checksums_sha256" ||
			    length($2) != 64 || $2 !~ /^[0-9a-f]+$/ ||
			    $2 != expected_checksums) invalid = 1
			next
		}
		{ invalid = 1 }
		END { if (invalid || NR != 3) exit 1 }
	' "$baseline_artifact_work_dir/commit.tsv" >/dev/null 2>&1 || {
		baseline_artifact_error 'published baseline commit marker is invalid'
		return 1
	}
}

baseline_validate_published_manifest() {
	baseline_published_manifest_result=$1
	awk -F '\t' -v expected_result="$baseline_published_manifest_result" '
		{
			if (NF != 2 || $1 !~ /^[a-z][a-z0-9_]*$/ ||
			    $2 ~ /[[:cntrl:]]/ || seen[$1]++) invalid = 1
		}
		NR == 1 {
			if ($1 != "schema" || $2 != "ajo.baseline.digitalocean.v2") invalid = 1
		}
		$1 == "result" {
			result_count++
			result_line = NR
			if ($2 != expected_result) invalid = 1
		}
		END {
			if (invalid || NR < 2 || result_count != 1 || result_line != NR) exit 1
		}
	' "$baseline_artifact_work_dir/manifest.tsv" >/dev/null 2>&1 || {
		baseline_artifact_error 'published baseline manifest is invalid'
		return 1
	}
}

baseline_artifact_validate_staging_entries() {
	for baseline_hidden_entry in \
		"$baseline_artifact_work_dir"/.[!.]* \
		"$baseline_artifact_work_dir"/..?*; do
		if [ -e "$baseline_hidden_entry" ] || [ -L "$baseline_hidden_entry" ]; then
			baseline_artifact_error 'baseline staging directory contains a hidden entry'
			return 1
		fi
	done
	for baseline_source_file in "$baseline_artifact_work_dir"/*; do
		if [ ! -e "$baseline_source_file" ] && [ ! -L "$baseline_source_file" ]; then
			continue
		fi
		baseline_source_name=${baseline_source_file##*/}
		case $baseline_source_name in
			commit.tsv|''|[!a-z0-9]*|*[!a-z0-9._-]*)
				baseline_artifact_error 'baseline staging directory contains an invalid entry'
				return 1
				;;
		esac
		baseline_artifact_file_identity "$baseline_source_file" >/dev/null || {
			baseline_artifact_error 'baseline staging entry is not a regular file'
			return 1
		}
	done
	baseline_artifact_file_identity \
		"$baseline_artifact_work_dir/manifest.tsv" >/dev/null || return 1
	baseline_artifact_file_identity \
		"$baseline_artifact_work_dir/checksums.sha256" >/dev/null || {
		baseline_artifact_error 'baseline checksum evidence is missing'
		return 1
	}
}

baseline_artifact_reserve_output() {
	baseline_artifact_output_identity=
	baseline_begin_creation_section
	if baseline_create_private_directory "$baseline_artifact_output_dir"; then
		baseline_artifact_output_identity=$baseline_created_directory_identity
	else
		baseline_artifact_error 'cannot reserve baseline output directory'
		baseline_finish_creation_section 1
		return $?
	fi
	baseline_finish_creation_section 0
}

baseline_artifact_link_staging_files() {
	for baseline_source_file in "$baseline_artifact_work_dir"/*; do
		if [ ! -e "$baseline_source_file" ] && [ ! -L "$baseline_source_file" ]; then
			continue
		fi
		baseline_artifact_output_is_owned || {
			baseline_artifact_error 'reserved baseline output directory was replaced'
			return 1
		}
		baseline_source_name=${baseline_source_file##*/}
		baseline_destination_file=$baseline_artifact_output_dir/$baseline_source_name
		if [ -e "$baseline_destination_file" ] || [ -L "$baseline_destination_file" ]; then
			baseline_artifact_error 'reserved baseline output directory contains an unexpected entry'
			return 1
		fi
		baseline_source_identity=$(baseline_artifact_file_identity \
			"$baseline_source_file") || {
			baseline_artifact_error 'cannot identify baseline staging file'
			return 1
		}
		if ! ln -T -- "$baseline_source_file" "$baseline_destination_file" 2>/dev/null; then
			:
		fi
		baseline_destination_identity=$(baseline_artifact_file_identity \
			"$baseline_destination_file") || {
			baseline_artifact_error 'cannot hard-link baseline evidence'
			return 1
		}
		[ "$baseline_destination_identity" = "$baseline_source_identity" ] || {
			baseline_artifact_error 'published baseline evidence is not a verified hard link'
			return 1
		}
		baseline_artifact_output_is_owned || {
			baseline_artifact_error 'reserved baseline output directory was replaced'
			return 1
		}
	done
}

baseline_artifact_remove_staging() {
	baseline_artifact_work_is_owned || {
		baseline_artifact_error 'baseline staging directory identity changed before commit'
		return 1
	}
	if ! rm -rf -- "$baseline_artifact_work_dir" 2>/dev/null; then
		:
	fi
	if [ -e "$baseline_artifact_work_dir" ] || [ -L "$baseline_artifact_work_dir" ]; then
		baseline_artifact_error 'cannot remove baseline staging directory before commit'
		return 1
	fi
}

baseline_artifact_write_commit() {
	baseline_commit_temporary=$baseline_artifact_output_dir/.commit.tsv.tmp
	baseline_commit_final=$baseline_artifact_output_dir/commit.tsv
	baseline_artifact_commit_temporary_identity=
	baseline_artifact_commit_identity=
	if [ -e "$baseline_commit_temporary" ] || [ -L "$baseline_commit_temporary" ] || \
		[ -e "$baseline_commit_final" ] || [ -L "$baseline_commit_final" ]; then
		baseline_artifact_error 'reserved baseline output directory contains a commit entry'
		return 1
	fi
	baseline_artifact_output_is_owned || {
		baseline_artifact_error 'reserved baseline output directory was replaced before commit'
		return 1
	}
	if ! (set -C; umask 077; {
		printf 'schema\tajo.baseline.commit.v1\n'
		printf 'result\t%s\n' "$baseline_artifact_result"
		printf 'checksums_sha256\t%s\n' "$baseline_artifact_checksums_sha256"
	} > "$baseline_commit_temporary") 2>/dev/null; then
		baseline_artifact_error 'cannot create temporary baseline commit marker'
		return 1
	fi
	baseline_artifact_file_identity "$baseline_commit_temporary" >/dev/null || {
		baseline_artifact_error 'temporary baseline commit marker is invalid'
		return 1
	}
	baseline_artifact_commit_temporary_identity=$(baseline_artifact_file_identity \
		"$baseline_commit_temporary") || {
			baseline_artifact_error 'cannot identify temporary baseline commit marker'
			return 1
		}
	baseline_artifact_output_is_owned || {
		baseline_artifact_error 'reserved baseline output directory was replaced before commit'
		return 1
	}
	baseline_artifact_file_has_identity "$baseline_commit_temporary" \
		"$baseline_artifact_commit_temporary_identity" || {
			baseline_artifact_error 'temporary baseline commit marker identity changed'
			baseline_artifact_output_identity=
			return 1
		}
	if [ -e "$baseline_artifact_work_dir" ] || [ -L "$baseline_artifact_work_dir" ]; then
		baseline_artifact_error 'baseline staging directory exists at commit time'
		return 1
	fi
	if ln -T -- "$baseline_commit_temporary" "$baseline_commit_final" 2>/dev/null; then
		baseline_commit_link_status=0
	else
		baseline_commit_link_status=$?
	fi
	baseline_commit_final_identity=$(baseline_artifact_file_identity \
		"$baseline_commit_final") || baseline_commit_final_identity=
	if [ "$baseline_commit_final_identity" != \
		"$baseline_artifact_commit_temporary_identity" ]; then
		if [ -e "$baseline_commit_final" ] || [ -L "$baseline_commit_final" ]; then
			baseline_artifact_error 'refusing a concurrent baseline commit marker'
			baseline_artifact_output_identity=
		elif [ "$baseline_commit_link_status" -ne 0 ]; then
			baseline_artifact_error 'cannot create baseline commit marker'
		else
			baseline_artifact_error 'baseline commit marker identity changed'
		fi
		return 1
	fi
	baseline_artifact_output_is_owned || {
		baseline_artifact_error 'reserved baseline output directory changed during commit'
		return 1
	}
	baseline_artifact_file_has_identity "$baseline_commit_temporary" \
		"$baseline_artifact_commit_temporary_identity" || {
			baseline_artifact_error 'temporary baseline commit marker identity changed'
			baseline_artifact_output_identity=
			return 1
		}
	if ! rm -f -- "$baseline_commit_temporary" 2>/dev/null; then
		:
	fi
	if [ -e "$baseline_commit_temporary" ] || [ -L "$baseline_commit_temporary" ]; then
		baseline_artifact_error 'cannot remove temporary baseline commit marker'
		return 1
	fi
	baseline_artifact_commit_identity=$baseline_commit_final_identity
	if baseline_artifact_commit_is_valid; then
		return 0
	fi
	baseline_current_commit_identity=$(baseline_artifact_file_identity \
		"$baseline_commit_final") || baseline_current_commit_identity=
	if [ -n "$baseline_current_commit_identity" ] && \
		[ "$baseline_current_commit_identity" != \
		"$baseline_artifact_commit_identity" ]; then
		baseline_artifact_output_identity=
	fi
	return 1
}

publish_baseline_artifact() {
	baseline_result=${1:-}
	[ -n "$baseline_artifact_work_dir" ] || {
		baseline_artifact_error 'no baseline artifact is active'
		return 1
	}
	case $baseline_result in
		pass|fail) ;;
		*)
			baseline_artifact_error 'baseline result must be pass or fail'
			return 1
			;;
	esac
	if ! baseline_artifact_work_is_owned; then
		baseline_artifact_error 'baseline staging directory identity changed before publication'
		reset_baseline_artifact_state
		return 1
	fi
	baseline_manifest_result=$(baseline_field_value result) || {
		baseline_artifact_error 'baseline result is missing from the final manifest'
		return 1
	}
	[ "$baseline_manifest_result" = "$baseline_result" ] || {
		baseline_artifact_error 'baseline result disagrees with the final manifest'
		return 1
	}
	if [ "$baseline_result" = pass ]; then
		validate_complete_baseline_artifact || return 1
	elif ! baseline_validate_checksums; then
		baseline_artifact_error 'failure baseline evidence checksums do not verify'
		return 1
	fi
	baseline_artifact_validate_staging_entries || return 1
	baseline_artifact_result=$baseline_result
	baseline_artifact_reserve_output || return 1
	baseline_artifact_link_staging_files || return 1
	baseline_artifact_checksums_sha256=$(baseline_artifact_sha256 \
		"$baseline_artifact_output_dir/checksums.sha256") || {
		baseline_artifact_error 'cannot identify published baseline checksums'
		return 1
	}
	baseline_artifact_remove_staging || return 1
	if ! baseline_artifact_write_commit; then
		if baseline_artifact_commit_is_valid; then
			reset_baseline_artifact_state
			return 0
		fi
		baseline_artifact_error 'cannot commit baseline artifact'
		return 1
	fi
	reset_baseline_artifact_state
}

abandon_baseline_artifact() {
	if [ -z "$baseline_artifact_work_dir" ] && \
		[ -z "$baseline_artifact_output_identity" ]; then
		return 0
	fi
	if baseline_artifact_commit_is_valid; then
		reset_baseline_artifact_state
		return 0
	fi
	baseline_cleanup_status=0
	if [ -n "$baseline_artifact_work_dir" ]; then
		case $baseline_artifact_work_dir in
			"$baseline_artifact_work_prefix"*) ;;
			*)
				baseline_artifact_error 'refusing to remove an unexpected baseline staging directory'
				baseline_cleanup_status=1
				;;
		esac
		baseline_work_suffix=${baseline_artifact_work_dir#"$baseline_artifact_work_prefix"}
		case $baseline_work_suffix in
			''|*/*)
				baseline_artifact_error 'refusing to remove an unexpected baseline staging directory'
				baseline_cleanup_status=1
				;;
		esac
		if [ -e "$baseline_artifact_work_dir" ] || [ -L "$baseline_artifact_work_dir" ]; then
			if baseline_artifact_work_is_owned; then
				if ! rm -rf -- "$baseline_artifact_work_dir" 2>/dev/null; then
					:
				fi
				if [ -e "$baseline_artifact_work_dir" ] || \
					[ -L "$baseline_artifact_work_dir" ]; then
					baseline_artifact_error 'baseline staging directory still exists after cleanup'
					baseline_cleanup_status=1
				fi
			else
				baseline_artifact_error 'refusing to remove a replaced baseline staging directory'
				baseline_cleanup_status=1
			fi
		fi
	fi
	if [ -n "$baseline_artifact_output_identity" ] && \
		{ [ -e "$baseline_artifact_output_dir" ] || \
		[ -L "$baseline_artifact_output_dir" ]; }; then
		if baseline_artifact_commit_is_valid; then
			reset_baseline_artifact_state
			return "$baseline_cleanup_status"
		fi
		if baseline_artifact_output_is_owned; then
			if ! rm -rf -- "$baseline_artifact_output_dir" 2>/dev/null; then
				:
			fi
			if [ -e "$baseline_artifact_output_dir" ] || \
				[ -L "$baseline_artifact_output_dir" ]; then
				baseline_artifact_error 'incomplete baseline output still exists after cleanup'
				baseline_cleanup_status=1
			fi
		else
			baseline_artifact_error 'refusing to remove a replaced baseline output directory'
			baseline_cleanup_status=1
		fi
	fi
	reset_baseline_artifact_state
	return "$baseline_cleanup_status"
}

# The verifier deliberately shadows producer state in a subshell so a read-only
# check cannot mutate the caller. It is defined after producer lifecycle code so
# ShellCheck can keep the intentional subshell diagnostic scoped to this API.
# shellcheck disable=SC2030
verify_published_baseline_artifact() (
	local baseline_artifact_work_dir baseline_artifact_work_identity
	if [ "$#" -ne 2 ]; then
		baseline_artifact_error \
			'published baseline verification requires a directory and expected result'
		exit 1
	fi
	baseline_published_requested_dir=$1
	baseline_published_expected_result=$2
	case $baseline_published_expected_result in
		pass|fail) ;;
		*)
			baseline_artifact_error 'published baseline expected result must be pass or fail'
			exit 1
			;;
	esac
	[ -n "$baseline_published_requested_dir" ] || {
		baseline_artifact_error 'published baseline directory is required'
		exit 1
	}
	baseline_published_tab=$(printf '\t')
	baseline_published_carriage_return=$(printf '\r')
	case $baseline_published_requested_dir in
		*"$baseline_published_tab"*|*"$baseline_published_carriage_return"*|*'
'*)
			baseline_artifact_error 'published baseline directory contains control characters'
			exit 1
			;;
	esac
	if ! printf '%s' "$baseline_published_requested_dir" | LC_ALL=C awk '
		/[[:cntrl:]]/ { invalid = 1 }
		END { exit invalid ? 1 : 0 }
	'; then
		baseline_artifact_error 'published baseline directory contains control characters'
		exit 1
	fi
	while [ "$baseline_published_requested_dir" != / ] && \
		[ "${baseline_published_requested_dir%/}" != \
		"$baseline_published_requested_dir" ]; do
		baseline_published_requested_dir=${baseline_published_requested_dir%/}
	done
	case $baseline_published_requested_dir in
		*/*)
			baseline_published_parent=${baseline_published_requested_dir%/*}
			baseline_published_name=${baseline_published_requested_dir##*/}
			[ -n "$baseline_published_parent" ] || baseline_published_parent=/
			;;
		*)
			baseline_published_parent=.
			baseline_published_name=$baseline_published_requested_dir
			;;
	esac
	case $baseline_published_name in
		''|.|..)
			baseline_artifact_error 'published baseline directory has an invalid name'
			exit 1
			;;
	esac
	baseline_published_resolved_parent=$(CDPATH='' cd -- \
		"$baseline_published_parent" 2>/dev/null && pwd -P) || {
		baseline_artifact_error 'cannot resolve published baseline parent directory'
		exit 1
	}
	case $baseline_published_resolved_parent in
		/) baseline_published_dir=/$baseline_published_name ;;
		*) baseline_published_dir=$baseline_published_resolved_parent/$baseline_published_name ;;
	esac
	LC_ALL=C
	export LC_ALL
	baseline_published_default_ifs=$(printf ' \t\nx') || exit 1
	IFS=${baseline_published_default_ifs%x}
	set +f
	baseline_published_initial_identity=$(baseline_artifact_directory_identity \
		"$baseline_published_dir") || {
		baseline_artifact_error 'published baseline is not a regular directory'
		exit 1
	}
	baseline_artifact_directory_is_private "$baseline_published_dir" || {
		baseline_artifact_error 'published baseline directory is not private'
		exit 1
	}
	baseline_published_initial_snapshot=$(baseline_published_entries_snapshot \
		"$baseline_published_dir" "$baseline_published_expected_result") || exit 1
	baseline_artifact_work_dir=$baseline_published_dir
	baseline_artifact_work_identity=$baseline_published_initial_identity
	baseline_validate_published_commit "$baseline_published_expected_result" || exit 1
	baseline_validate_published_manifest "$baseline_published_expected_result" || exit 1
	if [ "$baseline_published_expected_result" = pass ]; then
		validate_complete_baseline_artifact published || exit 1
	else
		baseline_validate_checksums published || exit 1
	fi
	baseline_published_final_snapshot=$(baseline_published_entries_snapshot \
		"$baseline_published_dir" "$baseline_published_expected_result") || exit 1
	[ "$baseline_published_final_snapshot" = \
		"$baseline_published_initial_snapshot" ] || {
		baseline_artifact_error 'published baseline entries changed during verification'
		exit 1
	}
	baseline_published_final_identity=$(baseline_artifact_directory_identity \
		"$baseline_published_dir") || {
		baseline_artifact_error 'published baseline directory disappeared during verification'
		exit 1
	}
	if [ "$baseline_published_final_identity" != \
		"$baseline_published_initial_identity" ] || \
		! baseline_artifact_directory_is_private "$baseline_published_dir"; then
		baseline_artifact_error 'published baseline directory changed during verification'
		exit 1
	fi
)
