#!/bin/sh

wait_for_http() {
	local http_port max_wait http_started http_previous http_current
	local http_elapsed http_remaining

	[ "$#" -le 2 ] || return 1
	http_port=${1:-8080}
	max_wait=${2:-15}
	case $http_port in
		''|0|*[!0-9]*) return 1 ;;
	esac
	case $max_wait in
		''|0|*[!0-9]*) return 1 ;;
	esac
	[ "$http_port" -le 65535 ] 2>/dev/null || return 1
	[ "$max_wait" -le 3600 ] 2>/dev/null || return 1
	command -v busybox >/dev/null 2>&1 || return 1
	command -v wget >/dev/null 2>&1 || return 1
	command -v date >/dev/null 2>&1 || return 1
	command -v sleep >/dev/null 2>&1 || return 1
	http_started=$(date +%s 2>/dev/null) || return 1
	case $http_started in
		''|0|*[!0-9]*) return 1 ;;
	esac
	http_previous=$http_started

	while true; do
		http_current=$(date +%s 2>/dev/null) || return 1
		case $http_current in
			''|0|*[!0-9]*) return 1 ;;
		esac
		[ "$http_current" -ge "$http_previous" ] || return 1
		http_previous=$http_current
		http_elapsed=$((http_current - http_started))
		http_remaining=$((max_wait - http_elapsed))
		[ "$http_remaining" -gt 0 ] || return 1
		if (
			busybox timeout -s KILL "$http_remaining" \
				wget -qO /dev/null "http://127.0.0.1:$http_port"
		) 2>/dev/null; then
			http_current=$(date +%s 2>/dev/null) || return 1
			case $http_current in
				''|0|*[!0-9]*) return 1 ;;
			esac
			[ "$http_current" -ge "$http_previous" ] || return 1
			http_elapsed=$((http_current - http_started))
			[ "$http_elapsed" -le "$max_wait" ] || return 1
			return 0
		fi

		http_current=$(date +%s 2>/dev/null) || return 1
		case $http_current in
			''|0|*[!0-9]*) return 1 ;;
		esac
		[ "$http_current" -ge "$http_previous" ] || return 1
		http_previous=$http_current
		http_elapsed=$((http_current - http_started))
		http_remaining=$((max_wait - http_elapsed))
		[ "$http_remaining" -gt 0 ] || return 1
		sleep 1 || return 1
	done
}

fetch_http_body() {
	local http_port max_wait

	[ "$#" -le 2 ] || return 1
	http_port=${1:-8080}
	max_wait=${2:-15}
	case $http_port in
		''|0|*[!0-9]*) return 1 ;;
	esac
	case $max_wait in
		''|0|*[!0-9]*) return 1 ;;
	esac
	[ "$http_port" -le 65535 ] 2>/dev/null || return 1
	[ "$max_wait" -le 3600 ] 2>/dev/null || return 1
	command -v busybox >/dev/null 2>&1 || return 1
	command -v wget >/dev/null 2>&1 || return 1

	busybox timeout -s KILL "$max_wait" \
		wget -T "$max_wait" -qO- "http://127.0.0.1:$http_port" 2>/dev/null
}

wait_for_ssh() {
	[ "$#" -le 2 ] || return 1
	local ssh_port=${1:-2222}
	local max_wait=${2:-120}
	local ssh_started ssh_previous ssh_current ssh_elapsed ssh_remaining
	local ssh_attempt_timeout ssh_sleep_seconds

	case $ssh_port in
		''|0|*[!0-9]*) return 1 ;;
	esac
	case $max_wait in
		''|0|*[!0-9]*) return 1 ;;
	esac
	[ "$ssh_port" -le 65535 ] 2>/dev/null || return 1
	[ "$max_wait" -le 3600 ] 2>/dev/null || return 1
	[ -n "${test_ssh_private_key_file:-}" ] && \
		[ -f "$test_ssh_private_key_file" ] || return 1
	command -v busybox >/dev/null 2>&1 || return 1
	command -v ssh >/dev/null 2>&1 || return 1
	command -v date >/dev/null 2>&1 || return 1
	command -v sleep >/dev/null 2>&1 || return 1

	log "Waiting for SSH on port $ssh_port (max ${max_wait}s)"
	ssh_started=$(date +%s 2>/dev/null) || return 1
	case $ssh_started in
		''|0|*[!0-9]*) return 1 ;;
	esac
	ssh_previous=$ssh_started

	while true; do
		ssh_current=$(date +%s 2>/dev/null) || return 1
		case $ssh_current in
			''|0|*[!0-9]*) return 1 ;;
		esac
		[ "$ssh_current" -ge "$ssh_previous" ] || return 1
		ssh_previous=$ssh_current
		ssh_elapsed=$((ssh_current - ssh_started))
		ssh_remaining=$((max_wait - ssh_elapsed))
		if [ "$ssh_remaining" -le 0 ]; then
			error "SSH did not become available within ${max_wait}s"
			return 1
		fi
		ssh_attempt_timeout=$ssh_remaining
		[ "$ssh_attempt_timeout" -le 5 ] || ssh_attempt_timeout=5

		if busybox timeout -s KILL "$ssh_attempt_timeout" \
			ssh -o StrictHostKeyChecking=no \
				-o UserKnownHostsFile=/dev/null \
				-o ConnectTimeout=2 \
				-o ServerAliveInterval=2 \
				-o ServerAliveCountMax=2 \
				-o LogLevel=ERROR \
				-i "$test_ssh_private_key_file" \
				-p "$ssh_port" \
				ajo@127.0.0.1 hostname >/dev/null 2>&1; then
			ssh_current=$(date +%s 2>/dev/null) || return 1
			[ "$ssh_current" -ge "$ssh_previous" ] || return 1
			ssh_elapsed=$((ssh_current - ssh_started))
			[ "$ssh_elapsed" -le "$max_wait" ] || return 1
			log "SSH is available (took ${ssh_elapsed}s)"
			return 0
		fi

		ssh_current=$(date +%s 2>/dev/null) || return 1
		case $ssh_current in
			''|0|*[!0-9]*) return 1 ;;
		esac
		[ "$ssh_current" -ge "$ssh_previous" ] || return 1
		ssh_previous=$ssh_current
		ssh_elapsed=$((ssh_current - ssh_started))
		ssh_remaining=$((max_wait - ssh_elapsed))
		if [ "$ssh_remaining" -le 0 ]; then
			error "SSH did not become available within ${max_wait}s"
			return 1
		fi
		ssh_sleep_seconds=2
		[ "$ssh_sleep_seconds" -le "$ssh_remaining" ] || \
			ssh_sleep_seconds=$ssh_remaining
		sleep "$ssh_sleep_seconds" || return 1
	done
}
