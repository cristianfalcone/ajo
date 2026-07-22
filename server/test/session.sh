#!/bin/sh

test_signal_generation=0

test_session_error() {
	printf '[ajo] [error] %s\n' "$*" >&2
}

validate_test_session_dir() {
	candidate=$1
	case $candidate in
		/tmp/ajo-server-test.*)
			suffix=${candidate#/tmp/ajo-server-test.}
			case $suffix in
				''|*/*|*[!A-Za-z0-9._-]*) return 1 ;;
				*) return 0 ;;
			esac
			;;
		*) return 1 ;;
	esac
}

read_test_path_identity() {
	local path=$1
	local identity
	local device inode owner mode file_type extra
	identity=$(LC_ALL=C stat -c '%d:%i:%u:%a:%F' "$path" 2>/dev/null) || return 1
	IFS=: read -r device inode owner mode file_type extra <<EOF
$identity
EOF
	[ -n "$device" ] && [ -n "$inode" ] && [ -n "$owner" ] && \
		[ -n "$mode" ] && [ "$file_type" = directory ] && \
		[ -z "$extra" ] || return 1
	for field in "$device" "$inode" "$owner" "$mode"; do
		case $field in
			*[!0-9]*) return 1 ;;
		esac
	done
	printf '%s\n' "$identity"
}

capture_test_session_dir_identity() {
	local expected_owner=$1
	local identity_owner_and_mode identity_owner identity_mode
	test_session_dir_identity=$(read_test_path_identity "$test_session_dir") || {
		unset test_session_dir_identity
		return 1
	}
	identity_owner_and_mode=${test_session_dir_identity#*:}
	identity_owner_and_mode=${identity_owner_and_mode#*:}
	identity_owner=${identity_owner_and_mode%%:*}
	identity_owner_and_mode=${identity_owner_and_mode#*:}
	identity_mode=${identity_owner_and_mode%%:*}
	[ "$identity_owner" = "$expected_owner" ] && [ "$identity_mode" = 700 ] || {
		unset test_session_dir_identity
		return 1
	}
}

defer_test_signal() {
	[ -n "${pending_test_signal_status:-}" ] || pending_test_signal_status=$1
	test_signal_generation=$((test_signal_generation + 1))
}

handle_test_signal() {
	local signal_status=$1
	defer_test_signal "$signal_status"
	if [ "${test_cleanup_active:-false}" = true ] || \
		[ "${test_lifecycle_critical:-false}" = true ]; then
		return 0
	fi
	exit "$signal_status"
}

install_test_run_traps() {
	trap cleanup_test_run EXIT
	trap 'handle_test_signal 129' HUP
	trap 'handle_test_signal 130' INT
	trap 'handle_test_signal 143' TERM
}

finish_test_lifecycle_critical() {
	local critical_status=$1
	if [ "$critical_status" -ne 0 ]; then
		test_lifecycle_critical=false
		if [ -n "${pending_test_signal_status:-}" ]; then
			pending_test_signal_status=
			exit "$critical_status"
		fi
		return "$critical_status"
	fi
	test_lifecycle_critical=false
	if [ -n "${pending_test_signal_status:-}" ]; then
		exit "$pending_test_signal_status"
	fi
}

begin_test_process_launch() {
	test_lifecycle_critical=true
}

read_test_process_identity_during_launch() {
	(
		trap '' HUP INT TERM
		read_test_process_identity "$1"
	)
}

finish_test_process_launch() {
	local owned_pid=$1
	local process_identity verified_process_identity
	case $owned_pid in
		''|*[!0-9]*|0|1)
			finish_test_lifecycle_critical 1 || return 1
			return 1
			;;
	esac
	process_identity=$(read_test_process_identity_during_launch \
		"$owned_pid") 2>/dev/null || {
		if [ -z "${pending_test_signal_status:-}" ]; then
				finish_test_lifecycle_critical 1 || return 1
				return 1
		fi
		if [ -z "$process_identity" ]; then
			process_identity=$(read_test_process_identity_during_launch \
				"$owned_pid") 2>/dev/null || {
					finish_test_lifecycle_critical 1 || return 1
					return 1
				}
		fi
		verified_process_identity=$(read_test_process_identity_during_launch \
			"$owned_pid") 2>/dev/null || {
				finish_test_lifecycle_critical 1 || return 1
				return 1
			}
		[ "$verified_process_identity" = "$process_identity" ] || {
			finish_test_lifecycle_critical 1 || return 1
			return 1
		}
		process_identity=$verified_process_identity
	}
	remember_test_process_identity "$owned_pid" "$process_identity"
	finish_test_lifecycle_critical 0
}

read_test_process_stat_identity() {
	local process_pid=$1
	local process_stat process_fields process_parent_pid process_start_time
	IFS= read -r process_stat < "/proc/$process_pid/stat" || return 1
	process_fields=${process_stat##*) }
	[ "$process_fields" != "$process_stat" ] || return 1
	# The remainder starts at field 3; ppid is field 4 and starttime is field 22.
	# Field splitting is intentional after removing the parenthesized command name.
	# shellcheck disable=SC2086
	set -- $process_fields
	[ "$#" -ge 20 ] || return 1
	process_parent_pid=$2
	process_start_time=${20}
	case $process_parent_pid:$process_start_time in
		:*|*:|*:*:*|*[!0-9:]*) return 1 ;;
	esac
	[ "$process_parent_pid" = "$$" ] || return 1
	printf '%s:%s\n' "$process_parent_pid" "$process_start_time"
}

read_test_process_identity() {
	local process_pid=$1
	local path_identity_before path_identity_after
	local stat_identity_before stat_identity_after
	case $process_pid in
		''|*[!0-9]*|0|1) return 1 ;;
	esac
	path_identity_before=$(read_test_path_identity "/proc/$process_pid") || return 1
	stat_identity_before=$(read_test_process_stat_identity "$process_pid") || return 1
	path_identity_after=$(read_test_path_identity "/proc/$process_pid") || return 1
	stat_identity_after=$(read_test_process_stat_identity "$process_pid") || return 1
	[ "$path_identity_before" = "$path_identity_after" ] && \
		[ "$stat_identity_before" = "$stat_identity_after" ] || return 1
	printf '%s/%s\n' "$path_identity_before" "$stat_identity_before"
}

append_test_process_identity() {
	local process_identity_record=$1
	if [ -n "${test_session_process_identities:-}" ]; then
		test_session_process_identities="$test_session_process_identities
$process_identity_record"
	else
		test_session_process_identities=$process_identity_record
	fi
}

forget_test_process_identity() {
	local process_pid=$1
	local recorded_pid recorded_identity
	local retained_identities=
	while IFS=' ' read -r recorded_pid recorded_identity; do
		[ -n "$recorded_pid" ] || continue
		[ "$recorded_pid" = "$process_pid" ] && continue
		if [ -n "$retained_identities" ]; then
			retained_identities="$retained_identities
$recorded_pid $recorded_identity"
		else
			retained_identities="$recorded_pid $recorded_identity"
		fi
	done <<EOF
${test_session_process_identities:-}
EOF
	test_session_process_identities=$retained_identities
}

remember_test_process_identity() {
	local process_pid=$1
	local process_identity=$2
	forget_test_process_identity "$process_pid"
	append_test_process_identity "$process_pid $process_identity"
}

find_test_process_identity() {
	local process_pid=$1
	local recorded_pid recorded_identity
	test_process_identity=
	while IFS=' ' read -r recorded_pid recorded_identity; do
		if [ "$recorded_pid" = "$process_pid" ]; then
			test_process_identity=$recorded_identity
			break
		fi
	done <<EOF
${test_session_process_identities:-}
EOF
	[ -n "$test_process_identity" ]
}

wait_for_test_child_completion() {
	local child_pid=$1
	local child_status
	local signal_generation_before signal_generation_after
	local wait_interrupted=false

	while :; do
		signal_generation_before=${test_signal_generation:-0}
		if wait "$child_pid"; then
			child_status=0
		else
			child_status=$?
		fi
		signal_generation_after=${test_signal_generation:-0}
		if [ "$signal_generation_after" -ne "$signal_generation_before" ]; then
			wait_interrupted=true
			continue
		fi
		if [ "$child_status" -eq 0 ]; then
			return 0
		fi
		case $child_status in
			129|130|143)
				if [ -n "${pending_test_signal_status:-}" ]; then
					wait_interrupted=true
					continue
				fi
				;;
			127)
				if [ "$wait_interrupted" = true ]; then
					return 125
				fi
				;;
		esac
		return "$child_status"
	done
}

run_test_signal_isolated_command() {
	local isolated_pid isolated_status

	(
		trap '' HUP INT TERM
		exec "$@"
	) &
	isolated_pid=$!
	if wait_for_test_child_completion "$isolated_pid"; then
		return 0
	else
		isolated_status=$?
	fi
	return "$isolated_status"
}

create_test_session_dir() {
	trap '' HUP INT TERM
	umask 077
	exec mktemp -d /tmp/ajo-server-test.XXXXXX
}

rollback_test_session() {
	remove_test_session
}

# test_process_stop_result is consumed by the harness that sources this module.
# shellcheck disable=SC2034
stop_test_session_process() {
	local owned_pid=$1
	local owned_process_identity current_process_identity
	test_process_stop_result=fail
	if [ -z "$owned_pid" ]; then
		test_process_stop_result=pass
		return 0
	fi
	case $owned_pid in
		*[!0-9]*|0|1)
			test_session_error 'refusing to stop an invalid test-session PID'
			return 1
			;;
	esac
	if ! find_test_process_identity "$owned_pid"; then
		test_session_error "refusing to stop a process without captured ownership: $owned_pid"
		return 1
	fi
	owned_process_identity=$test_process_identity
	if ! current_process_identity=$(read_test_process_identity "$owned_pid"); then
		if [ -e "/proc/$owned_pid" ]; then
			test_session_error "cannot verify test-session process ownership: $owned_pid"
			return 1
		fi
		wait "$owned_pid" 2>/dev/null || true
		forget_test_process_identity "$owned_pid"
		test_process_stop_result=pass
		return 0
	fi
	[ "$current_process_identity" = "$owned_process_identity" ] || {
		test_session_error "refusing to stop a process with changed ownership: $owned_pid"
		return 1
	}

	if ! kill "$owned_pid" 2>/dev/null; then
		[ ! -e "/proc/$owned_pid" ] || return 1
		wait "$owned_pid" 2>/dev/null || true
		forget_test_process_identity "$owned_pid"
		test_process_stop_result=pass
		return 0
	fi
	sleep 1
	if kill -0 "$owned_pid" 2>/dev/null; then
		current_process_identity=$(read_test_process_identity "$owned_pid") || {
			test_session_error "cannot verify test-session process ownership before KILL: $owned_pid"
			return 1
		}
		[ "$current_process_identity" = "$owned_process_identity" ] || {
			test_session_error "refusing to KILL a process with changed ownership: $owned_pid"
			return 1
		}
		kill -KILL "$owned_pid" 2>/dev/null || return 1
	fi
	wait "$owned_pid" 2>/dev/null || true
	if [ -e "/proc/$owned_pid" ]; then
		test_session_error "test-session process still exists after KILL: $owned_pid"
		return 1
	fi
	forget_test_process_identity "$owned_pid"
	test_process_stop_result=pass
	return 0
}

start_test_session() {
	local expected_session_owner
	command -v cleanup_test_run >/dev/null 2>&1 || {
		test_session_error 'cleanup_test_run must be defined before starting a test session'
		return 1
	}
	command -v ssh-keygen >/dev/null 2>&1 || {
		test_session_error 'required command not found: ssh-keygen'
		return 1
	}
	command -v stat >/dev/null 2>&1 || {
		test_session_error 'required command not found: stat'
		return 1
	}
	command -v id >/dev/null 2>&1 || {
		test_session_error 'required command not found: id'
		return 1
	}
	expected_session_owner=$(id -u) || {
		test_session_error 'cannot identify the test-session owner'
		return 1
	}
	case $expected_session_owner in
		''|*[!0-9]*)
			test_session_error 'test-session owner is invalid'
			return 1
			;;
	esac
	[ -z "${test_session_dir:-}" ] || {
		test_session_error 'a test session is already active'
		return 1
	}

	unset test_session_dir test_session_dir_identity test_ssh_private_key_file \
		AJO_TEST_SSH_PUBLIC_KEY
	pending_test_signal_status=
	test_cleanup_active=false
	test_lifecycle_critical=false
	test_session_process_identities=
	install_test_run_traps
	test_lifecycle_critical=true
	local created_session_dir=
	local create_status
	if created_session_dir=$(create_test_session_dir); then
		create_status=0
	else
		create_status=$?
	fi
	if [ -n "$created_session_dir" ]; then
		test_session_dir=$created_session_dir
	fi
	if [ "$create_status" -ne 0 ]; then
		test_session_error 'cannot create test session directory'
		if validate_test_session_dir "${test_session_dir:-}" && \
			[ -d "$test_session_dir" ] && [ ! -L "$test_session_dir" ]; then
			if ! capture_test_session_dir_identity "$expected_session_owner" || \
				! rollback_test_session; then
				finish_test_lifecycle_critical 1 || return 1
				return 1
			fi
		else
			unset test_session_dir
		fi
		finish_test_lifecycle_critical "$create_status" || return 1
		return 1
	fi
	if ! validate_test_session_dir "${test_session_dir:-}" || \
		[ ! -d "$test_session_dir" ] || [ -L "$test_session_dir" ]; then
		test_session_error 'mktemp returned an unsafe test session directory'
		if validate_test_session_dir "${test_session_dir:-}" && \
			[ -d "$test_session_dir" ] && [ ! -L "$test_session_dir" ]; then
			if ! rollback_test_session; then
				finish_test_lifecycle_critical 1 || return 1
				return 1
			fi
		else
			unset test_session_dir
		fi
		finish_test_lifecycle_critical 1 || return 1
		return 1
	fi
	if ! capture_test_session_dir_identity "$expected_session_owner"; then
		test_session_error 'test session directory has unsafe ownership or mode'
		finish_test_lifecycle_critical 1 || return 1
		return 1
	fi
	finish_test_lifecycle_critical 0
	test_ssh_private_key_file=$test_session_dir/id_ed25519
	if ! (umask 077 && ssh-keygen -q -t ed25519 -N '' -C ajo-server-test -f "$test_ssh_private_key_file"); then
		test_session_error 'cannot generate ephemeral test SSH key'
		rollback_test_session
		return 1
	fi
	chmod 0600 "$test_ssh_private_key_file" "$test_ssh_private_key_file.pub" || {
		test_session_error 'cannot secure ephemeral test SSH key'
		rollback_test_session
		return 1
	}

	if ! derived_public_key=$(ssh-keygen -y -f "$test_ssh_private_key_file"); then
		test_session_error 'cannot derive ephemeral test SSH public key'
		rollback_test_session
		return 1
	fi
	case $derived_public_key in
		'ssh-ed25519 '*)
			public_key_material=${derived_public_key#ssh-ed25519 }
			public_key_material=${public_key_material%% *}
			case $public_key_material in
				''|*[!A-Za-z0-9+/=]*)
					test_session_error 'generated test SSH key has invalid public data'
					rollback_test_session
					return 1
					;;
			esac
			AJO_TEST_SSH_PUBLIC_KEY="ssh-ed25519 $public_key_material"
			;;
		*)
			test_session_error 'generated test SSH key has an unexpected type'
			rollback_test_session
			return 1
			;;
	esac
	export AJO_TEST_SSH_PUBLIC_KEY
}

remove_test_session() {
	owned_session_dir=${test_session_dir:-}
	owned_session_dir_identity=${test_session_dir_identity:-}
	unset test_ssh_private_key_file AJO_TEST_SSH_PUBLIC_KEY
	[ -n "$owned_session_dir" ] || {
		unset test_session_dir test_session_dir_identity
		return 0
	}
	validate_test_session_dir "$owned_session_dir" || {
		test_session_error "refusing to remove unsafe test session directory: $owned_session_dir"
		return 1
	}
	[ -n "$owned_session_dir_identity" ] || {
		test_session_error "refusing to remove a test session directory without ownership identity: $owned_session_dir"
		return 1
	}
	current_session_dir_identity=$(read_test_path_identity "$owned_session_dir") || {
		test_session_error "cannot verify test session directory ownership: $owned_session_dir"
		return 1
	}
	[ "$current_session_dir_identity" = "$owned_session_dir_identity" ] || {
		test_session_error "refusing to remove a replaced test session directory: $owned_session_dir"
		return 1
	}
	if run_test_signal_isolated_command rm -rf -- "$owned_session_dir"; then
		unset test_session_dir test_session_dir_identity
		return 0
	fi
	test_session_error "cannot remove test session directory: $owned_session_dir"
	return 1
}
