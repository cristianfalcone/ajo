#!/bin/sh

test_session_error() {
	printf '[ajo] [error] %s\n' "$*" >&2
}

validate_test_session_dir() {
	candidate=$1
	case $candidate in
		/tmp/ajo-server-test.*)
			suffix=${candidate#/tmp/ajo-server-test.}
			case $suffix in
				''|*/*) return 1 ;;
				*) return 0 ;;
			esac
			;;
		*) return 1 ;;
	esac
}

rollback_test_session() {
	remove_test_session || return 1
	return 1
}

stop_test_session_process() {
	owned_pid=$1
	[ -n "$owned_pid" ] || return 0
	case $owned_pid in
		*[!0-9]*|0|1)
			test_session_error 'refusing to stop an invalid test-session PID'
			return 1
			;;
	esac
	if ! kill -0 "$owned_pid" 2>/dev/null; then
		wait "$owned_pid" 2>/dev/null || true
		return 0
	fi

	kill "$owned_pid" 2>/dev/null || return 1
	sleep 1
	if kill -0 "$owned_pid" 2>/dev/null; then
		kill -KILL "$owned_pid" 2>/dev/null || return 1
	fi
	wait "$owned_pid" 2>/dev/null || true
	return 0
}

start_test_session() {
	command -v cleanup_test_run >/dev/null 2>&1 || {
		test_session_error 'cleanup_test_run must be defined before starting a test session'
		return 1
	}
	command -v ssh-keygen >/dev/null 2>&1 || {
		test_session_error 'required command not found: ssh-keygen'
		return 1
	}
	[ -z "${test_session_dir:-}" ] || {
		test_session_error 'a test session is already active'
		return 1
	}

	unset test_session_dir test_ssh_private_key_file AJO_TEST_SSH_PUBLIC_KEY
	test_session_dir=$(mktemp -d /tmp/ajo-server-test.XXXXXX) || {
		test_session_error 'cannot create test session directory'
		return 1
	}
	validate_test_session_dir "$test_session_dir" || {
		test_session_error 'mktemp returned an unsafe test session directory'
		return 1
	}

	trap cleanup_test_run EXIT
	trap 'exit 129' HUP
	trap 'exit 130' INT
	trap 'exit 143' TERM

	chmod 0700 "$test_session_dir" || {
		test_session_error 'cannot secure test session directory'
		rollback_test_session
		return 1
	}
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
	unset test_ssh_private_key_file AJO_TEST_SSH_PUBLIC_KEY
	[ -n "$owned_session_dir" ] || {
		unset test_session_dir
		return 0
	}
	validate_test_session_dir "$owned_session_dir" || {
		test_session_error "refusing to remove unsafe test session directory: $owned_session_dir"
		return 1
	}
	if rm -rf -- "$owned_session_dir"; then
		unset test_session_dir
		return 0
	fi
	test_session_error "cannot remove test session directory: $owned_session_dir"
	return 1
}
