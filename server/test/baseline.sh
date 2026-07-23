#!/bin/sh
set -eu

LC_ALL=C
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export LC_ALL PATH

carriage_return=$(printf '\r')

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
	exit "${pending_signal:-1}"
}

is_uint() {
	case ${1:-} in
		''|*[!0-9]*) return 1 ;;
		*) return 0 ;;
	esac
}

monotonic_ms() {
	awk '
		NR == 1 && $1 ~ /^[0-9]+([.][0-9]+)?$/ {
			split($1, part, ".")
			fraction = part[2] "000"
			print (part[1] * 1000) + substr(fraction, 1, 3)
			valid = 1
		}
		END { if (!valid) exit 1 }
	' /proc/uptime 2>/dev/null
}

path_identity() {
	identity_path=$1
	identity_expected_owner=$2
	identity_expected_mode=$3
	identity_value=$(stat -c '%d:%i:%u:%a:%F' -- \
		"$identity_path" 2>/dev/null) || return 1
	IFS=: read -r identity_device identity_inode identity_owner \
		identity_mode identity_type identity_extra <<EOF
$identity_value
EOF
	[ -n "$identity_device" ] && [ -n "$identity_inode" ] &&
		[ "$identity_owner" = "$identity_expected_owner" ] &&
		[ "$identity_mode" = "$identity_expected_mode" ] &&
		[ "$identity_type" = directory ] && [ -z "$identity_extra" ] ||
		return 1
	case $identity_device:$identity_inode:$identity_owner:$identity_mode in
		:*|*:|*:*:*:*:*|*[!0-9:]*) return 1 ;;
	esac
	printf '%s\n' "$identity_value"
}

path_has_mount() {
	mount_root=$1
	[ -r /proc/self/mountinfo ] || return 2
	if awk -v root="$mount_root" '
		$5 == root || index($5, root "/") == 1 { found = 1 }
		END { exit found ? 0 : 1 }
	' /proc/self/mountinfo
	then
		return 0
	else
		mount_status=$?
	fi
	[ "$mount_status" -eq 1 ] && return 1
	return 2
}

trusted_output_parent() {
	trusted_path=$output_parent
	output_parent_identity=
	while true; do
		trusted_value=$(stat -c '%d:%i:%u:%a:%F' -- \
			"$trusted_path" 2>/dev/null) || return 1
		IFS=: read -r trusted_device trusted_inode trusted_owner \
			trusted_mode trusted_type trusted_extra <<EOF
$trusted_value
EOF
		[ -n "$trusted_device" ] && [ -n "$trusted_inode" ] &&
			[ "$trusted_owner" = 0 ] &&
			[ "$trusted_type" = directory ] &&
			[ -z "$trusted_extra" ] || return 1
		case $trusted_device:$trusted_inode in
			:*|*:|*:*:*|*[!0-9:]*) return 1 ;;
		esac
		case $trusted_mode in
			1777|[0-7][0145][0145]) ;;
			*) return 1 ;;
		esac
		if [ "$trusted_path" = "$output_parent" ]; then
			output_parent_identity=$trusted_value
		fi
		[ "$trusted_path" != / ] || break
		trusted_path=${trusted_path%/*}
		[ -n "$trusted_path" ] || trusted_path=/
	done
	[ -n "$output_parent_identity" ]
}

output_parent_is_same() {
	[ -n "${output_parent_identity:-}" ] || return 1
	current_parent_identity=$(stat -c '%d:%i:%u:%a:%F' -- \
		"$output_parent" 2>/dev/null) || return 1
	[ "$current_parent_identity" = "$output_parent_identity" ]
}

read_process_start() {
	process_pid=$1
	process_require_parent=${2:-}
	case $process_pid in
		''|*[!0-9]*|0|1) return 1 ;;
	esac
	IFS= read -r process_stat < "/proc/$process_pid/stat" || return 1
	process_fields=${process_stat##*) }
	[ "$process_fields" != "$process_stat" ] || return 1
	# The remainder starts at field 3; PPID is field 4 and starttime is field 22.
	# shellcheck disable=SC2086
	set -- $process_fields
	[ "$#" -ge 20 ] || return 1
	process_parent=$2
	process_start=${20}
	case $process_parent:$process_start in
		:*|*:|*:*:*|*[!0-9:]*) return 1 ;;
	esac
	if [ -n "$process_require_parent" ]; then
		[ "$process_parent" = "$process_require_parent" ] || return 1
	fi
	printf '%s\n' "$process_start"
}

stop_owned_process() {
	owned_pid=$1
	owned_start=$2
	[ -n "$owned_pid" ] || return 0
	if [ -z "$owned_start" ]; then
		if owned_start=$(read_process_start "$owned_pid" "$$" 2>/dev/null); then
			:
		elif [ ! -e "/proc/$owned_pid" ]; then
			wait "$owned_pid" 2>/dev/null || true
			return 0
		else
			return 1
		fi
	fi
	case $owned_pid:$owned_start in
		:*|*:|*:*:*|*[!0-9:]*) return 1 ;;
	esac

	if ! current_start=$(read_process_start "$owned_pid" 2>/dev/null); then
		[ ! -e "/proc/$owned_pid" ] || return 1
		wait "$owned_pid" 2>/dev/null || true
		return 0
	fi
	[ "$current_start" = "$owned_start" ] || return 1
	kill "$owned_pid" 2>/dev/null || {
		[ ! -e "/proc/$owned_pid" ] || return 1
		wait "$owned_pid" 2>/dev/null || true
		return 0
	}

	stop_attempt=0
	while [ "$stop_attempt" -lt 5 ]; do
		sleep 1
		if ! current_start=$(read_process_start "$owned_pid" 2>/dev/null); then
			[ ! -e "/proc/$owned_pid" ] || return 1
			wait "$owned_pid" 2>/dev/null || true
			return 0
		fi
		[ "$current_start" = "$owned_start" ] || {
			wait "$owned_pid" 2>/dev/null || true
			return 0
		}
		stop_attempt=$((stop_attempt + 1))
	done

	current_start=$(read_process_start "$owned_pid" 2>/dev/null) || return 1
	[ "$current_start" = "$owned_start" ] || return 0
	kill -KILL "$owned_pid" 2>/dev/null || return 1
	wait "$owned_pid" 2>/dev/null || true
	if current_start=$(read_process_start "$owned_pid" 2>/dev/null); then
		[ "$current_start" != "$owned_start" ] || return 1
	elif [ -e "/proc/$owned_pid" ]; then
		return 1
	fi
}

metadata_alias_present() {
	metadata_state=$(ip -o -4 addr show dev lo to \
		169.254.169.254/32 2>/dev/null) || return 2
	[ -n "$metadata_state" ]
}

remove_metadata_alias() {
	[ "${metadata_alias_owned:-false}" = true ] || return 0
	if metadata_alias_present; then
		:
	else
		metadata_status=$?
		[ "$metadata_status" -eq 1 ] || return 1
		metadata_alias_owned=false
		return 0
	fi
	ip addr del 169.254.169.254/32 dev lo >/dev/null 2>&1 || return 1
	if metadata_alias_present; then
		return 1
	else
		metadata_status=$?
	fi
	[ "$metadata_status" -eq 1 ] || return 1
	metadata_alias_owned=false
}

output_entry_is_known() {
	case $1 in
		manifest.tsv|metrics.tsv|budgets.tsv|checksums.sha256|\
		repository-check.log|build.log|qemu.log|builder-metrics.txt|\
		guest-metrics.tsv|workload.tsv|apk-installed.txt|processes.txt|\
		services.txt|world.txt|commit.tsv)
			return 0
			;;
		*) return 1 ;;
	esac
}

remove_owned_output() {
	[ "${output_created:-false}" = true ] || return 0
	output_parent_is_same || return 1
	if [ -z "${output_identity:-}" ]; then
		output_identity=$(path_identity "$output_dir" 0 700) || return 1
	fi
	current_identity=$(path_identity "$output_dir" 0 700) || return 1
	[ "$current_identity" = "$output_identity" ] || return 1
	if path_has_mount "$output_dir"; then
		return 1
	else
		mount_status=$?
	fi
	[ "$mount_status" -eq 1 ] || return 1

	for output_entry in "$output_dir"/* "$output_dir"/.[!.]* \
		"$output_dir"/..?*
	do
		[ -e "$output_entry" ] || [ -L "$output_entry" ] || continue
		output_name=${output_entry##*/}
		output_entry_is_known "$output_name" &&
			[ -f "$output_entry" ] && [ ! -L "$output_entry" ] ||
			return 1
	done
	for output_name in manifest.tsv metrics.tsv budgets.tsv checksums.sha256 \
		repository-check.log build.log qemu.log builder-metrics.txt \
		guest-metrics.tsv workload.tsv apk-installed.txt processes.txt \
		services.txt world.txt commit.tsv
	do
		output_parent_is_same || return 1
		current_identity=$(path_identity "$output_dir" 0 700) || return 1
		[ "$current_identity" = "$output_identity" ] || return 1
		output_entry=$output_dir/$output_name
		[ ! -e "$output_entry" ] && [ ! -L "$output_entry" ] ||
			rm -f -- "$output_entry" || return 1
	done
	output_parent_is_same || return 1
	current_identity=$(path_identity "$output_dir" 0 700) || return 1
	[ "$current_identity" = "$output_identity" ] || return 1
	rmdir -- "$output_dir" || return 1
	output_created=false
	output_identity=
}

remove_session() {
	[ "${session_created:-false}" = true ] || return 0
	case $session_dir in
		/tmp/ajo-baseline.*)
			session_suffix=${session_dir#/tmp/ajo-baseline.}
			case $session_suffix in
				''|*/*|*[!A-Za-z0-9._-]*) return 1 ;;
			esac
			;;
		*) return 1 ;;
	esac
	if [ -z "${session_identity:-}" ]; then
		session_identity=$(path_identity "$session_dir" 0 700) || return 1
	fi
	current_identity=$(path_identity "$session_dir" 0 700) || return 1
	[ "$current_identity" = "$session_identity" ] || return 1
	if path_has_mount "$session_dir"; then
		return 1
	else
		mount_status=$?
	fi
	[ "$mount_status" -eq 1 ] || return 1
	rm -rf -- "$session_dir" || return 1
	[ ! -e "$session_dir" ] && [ ! -L "$session_dir" ] || return 1
	session_created=false
	session_dir=
	session_identity=
}

signal_handler() {
	signal_status=$1
	[ -n "${pending_signal:-}" ] || pending_signal=$signal_status
	[ "${critical_section:-false}" = true ] || exit "$signal_status"
}

finish_critical() {
	critical_section=false
	if [ -n "${pending_signal:-}" ]; then
		exit "$pending_signal"
	fi
}

cleanup() {
	cleanup_status=$?
	trap - EXIT
	trap '' HUP INT TERM
	set +e
	cleanup_failed=false

	if ! stop_owned_process "${qemu_pid:-}" "${qemu_start:-}" 2>/dev/null; then
		error 'cannot stop the owned QEMU process safely'
		cleanup_failed=true
	else
		qemu_pid=
		qemu_start=
	fi
	if ! stop_owned_process "${php_pid:-}" "${php_start:-}" 2>/dev/null; then
		error 'cannot stop the owned metadata process safely'
		cleanup_failed=true
	else
		php_pid=
		php_start=
	fi
	if ! remove_metadata_alias 2>/dev/null; then
		error 'cannot remove the owned metadata address'
		cleanup_failed=true
	fi
	if [ "${output_committed:-false}" != true ] &&
		! remove_owned_output 2>/dev/null; then
		error 'cannot remove the incomplete owned output'
		cleanup_failed=true
	fi
	if [ -z "${qemu_pid:-}${php_pid:-}" ] &&
		! remove_session 2>/dev/null
	then
		error 'cannot remove the owned baseline session'
		cleanup_failed=true
	fi
	if [ "$cleanup_failed" = true ] && [ "$cleanup_status" -eq 0 ]; then
		cleanup_status=1
	fi
	exit "$cleanup_status"
}

require_commands() {
	missing_commands=
	for required_command in "$@"; do
		command -v "$required_command" >/dev/null 2>&1 ||
			missing_commands="$missing_commands $required_command"
	done
	[ -z "$missing_commands" ] || {
		error "required commands not found:$missing_commands"
		return 1
	}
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
		pwd -P 2>/dev/null) ||
		return 1
	if [ "$output_parent" = / ]; then
		output_dir=/$output_leaf
	else
		output_dir=$output_parent/$output_leaf
	fi
	[ ! -e "$output_dir" ] && [ ! -L "$output_dir" ]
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
		PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
		SHELL=/bin/ash \
		USER="$operator" \
		GIT_CONFIG_NOSYSTEM=1 \
		GIT_CONFIG_GLOBAL=/dev/null \
		"$repo_root/check.sh"
}

capture_builder_state() {
	state_output=$1
	state_raw=$session_dir/builder-state.raw
	: > "$state_raw" || return 1

	for nbd_pid_file in /sys/block/nbd[0-9]*/pid; do
		[ -r "$nbd_pid_file" ] || continue
		nbd_name=${nbd_pid_file#/sys/block/}
		nbd_name=${nbd_name%/pid}
		IFS= read -r nbd_pid < "$nbd_pid_file" || return 1
		is_uint "$nbd_pid" && [ "$nbd_pid" -gt 0 ] || return 1
		nbd_size=$(blockdev --getsize64 "/dev/$nbd_name" 2>/dev/null) ||
			return 1
		is_uint "$nbd_size" || return 1
		printf 'nbd\t%s\t%s:%s\n' "$nbd_name" "$nbd_size" "$nbd_pid" \
			>> "$state_raw" || return 1
	done

	awk '
		$5 ~ "^/tmp/make[.][^/]+(/|$)" {
			print "mount\t" $5 "\t" $3
		}
	' /proc/self/mountinfo >> "$state_raw" || return 1

	for temporary_entry in /tmp/make.* /tmp/tmp.*; do
		[ -e "$temporary_entry" ] || [ -L "$temporary_entry" ] || continue
		temporary_identity=$(stat -c '%d:%i:%F' -- \
			"$temporary_entry" 2>/dev/null) || return 1
		printf 'entry\t%s\t%s\n' "$temporary_entry" "$temporary_identity" \
			>> "$state_raw" || return 1
	done
	sort "$state_raw" > "$state_output" || return 1
	rm -f -- "$state_raw"
}

sha256_file() {
	hash_line=$(sha256sum "$1" 2>/dev/null) || return 1
	# sha256sum emits the digest as its first whitespace-delimited field.
	# shellcheck disable=SC2086
	set -- $hash_line
	[ "$#" -ge 1 ] || return 1
	hash_value=$1
	[ "${#hash_value}" -eq 64 ] || return 1
	case $hash_value in
		*[!0-9a-f]*) return 1 ;;
	esac
	printf '%s\n' "$hash_value"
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
			sub(/^    "format":[[:space:]]*"/, "", value)
			sub(/"[,]?[[:space:]]*$/, "", value)
			count++
		}
		END {
			if (count == 1) print value
			else exit 1
		}
	' "$1"
}

guest_value() {
	guest_file=$1
	guest_key=$2
	awk -F '\t' -v key="$guest_key" '
		NF == 2 && $1 == key { value = $2; count++ }
		END { if (count == 1) print value; else exit 1 }
	' "$guest_file"
}

ssh_command() {
	ssh_timeout=$1
	shift
	busybox timeout -s KILL "$ssh_timeout" \
		ssh \
		-o BatchMode=yes \
		-o ConnectTimeout=5 \
		-o ServerAliveInterval=5 \
		-o ServerAliveCountMax=2 \
		-o StrictHostKeyChecking=accept-new \
		-o UserKnownHostsFile="$known_hosts" \
		-o GlobalKnownHostsFile=/dev/null \
		-o LogLevel=ERROR \
		-o IdentitiesOnly=yes \
		-o IdentityAgent=none \
		-i "$ssh_private_key" \
		-p 2222 \
		ajo@127.0.0.1 "$@"
}

wait_for_ssh() {
	ssh_deadline=$((qemu_started_ms + 120000))
	while true; do
		ssh_now=$(monotonic_ms) || return 1
		[ "$ssh_now" -lt "$ssh_deadline" ] || return 1
		if ssh_command 6 true >/dev/null 2>&1; then
			ssh_ready_ms=$(monotonic_ms) || return 1
			ssh_ready_duration_ms=$((ssh_ready_ms - qemu_started_ms))
			return 0
		fi
		sleep 1
	done
}

wait_for_first_boot() {
	first_boot_deadline=$((qemu_started_ms + 120000))
	while true; do
		first_boot_now=$(monotonic_ms) || return 1
		[ "$first_boot_now" -lt "$first_boot_deadline" ] || return 1
		if ssh_command 6 \
			'test -f /var/lib/ajo/.bootstrapped' >/dev/null 2>&1; then
			first_boot_ready_ms=$(monotonic_ms) || return 1
			bootstrap_ready_duration_ms=$((first_boot_ready_ms - qemu_started_ms))
			return 0
		fi
		sleep 1
	done
}

verify_first_boot() {
	guest_hostname=$(ssh_command 10 hostname 2>/dev/null) || return 1
	[ "$guest_hostname" = ajo-test ] || return 1
	# HOME expands in the remote shell.
	# shellcheck disable=SC2016
	guest_authorized_keys=$(ssh_command 10 \
		'cat "$HOME/.ssh/authorized_keys"' 2>/dev/null) || return 1
	[ "$guest_authorized_keys" = "$ssh_public_key" ]
}

capture_guest_file() {
	guest_output=$1
	shift
	if ssh_command 70 "$@" > "$guest_output" \
		2> "$session_dir/ssh.stderr"
	then
		[ -s "$guest_output" ]
	else
		return 1
	fi
}

start_metadata() {
	if metadata_alias_present; then
		die 'metadata address already exists; refusing to share its ownership'
	else
		metadata_status=$?
	fi
	[ "$metadata_status" -eq 1 ] ||
		die 'cannot inspect the metadata address'
	critical_section=true
	if ip addr add 169.254.169.254/32 dev lo >/dev/null 2>&1; then
		metadata_alias_owned=true
	else
		finish_critical
		die 'cannot add the metadata address'
	fi
	finish_critical
	metadata_alias_present ||
		die 'metadata address is absent after creation'

	critical_section=true
	env AJO_TEST_SSH_PUBLIC_KEY="$ssh_public_key" \
		php -S 169.254.169.254:80 \
		-t "$source_root/test/metadata/digitalocean" \
		> "$session_dir/metadata.log" 2>&1 &
	php_pid=$!
	php_start=$(read_process_start "$php_pid" "$$") ||
		die 'cannot capture metadata process ownership'
	finish_critical

	metadata_attempt=0
	while [ "$metadata_attempt" -lt 10 ]; do
		if metadata_hostname=$(wget -T 2 -qO- \
			http://169.254.169.254/metadata/v1/hostname 2>/dev/null) &&
			metadata_key=$(wget -T 2 -qO- \
				http://169.254.169.254/metadata/v1/public-keys \
				2>/dev/null) &&
			[ "$metadata_hostname" = ajo-test ] &&
			[ "$metadata_key" = "$ssh_public_key" ]
		then
			return 0
		fi
		metadata_attempt=$((metadata_attempt + 1))
		sleep 1
	done
	die 'metadata fixture did not become ready'
}

start_qemu() {
	qemu_started_ms=$(monotonic_ms) ||
		die 'cannot read the QEMU start clock'
	critical_section=true
	qemu-system-x86_64 \
		-machine q35,accel=kvm \
		-cpu host \
		-m 512 \
		-smp 1 \
		-drive "file=$qcow2_path,format=qcow2,if=virtio" \
		-snapshot \
		-netdev user,id=net0,hostfwd=tcp:127.0.0.1:2222-:22,hostfwd=tcp:127.0.0.1:8080-:80 \
		-device virtio-net-pci,netdev=net0 \
		-display none \
		-monitor none \
		-no-reboot \
		-serial stdio > "$evidence_dir/qemu.log" 2>&1 &
	qemu_pid=$!
	qemu_start=$(read_process_start "$qemu_pid" "$$") ||
		die 'cannot capture QEMU process ownership'
	finish_critical
	sleep 1
	current_start=$(read_process_start "$qemu_pid" 2>/dev/null) ||
		die 'QEMU exited before boot'
	[ "$current_start" = "$qemu_start" ] ||
		die 'QEMU ownership changed during launch'
}

capture_guest_metrics() {
	if ! busybox timeout -s KILL 70 \
		ssh \
		-o BatchMode=yes \
		-o ConnectTimeout=5 \
		-o ServerAliveInterval=5 \
		-o ServerAliveCountMax=2 \
		-o StrictHostKeyChecking=accept-new \
		-o UserKnownHostsFile="$known_hosts" \
		-o GlobalKnownHostsFile=/dev/null \
		-o LogLevel=ERROR \
		-o IdentitiesOnly=yes \
		-o IdentityAgent=none \
		-i "$ssh_private_key" \
		-p 2222 \
		ajo@127.0.0.1 \
		'busybox timeout -s KILL 60 ash -s -- snapshot' \
		< "$source_root/test/guest-metrics.sh" \
		> "$evidence_dir/guest-metrics.tsv" \
		2> "$session_dir/guest-metrics.stderr"
	then
		for guest_stage in memory filesystem package process OpenRC; do
			if grep -Fxq \
				"[ajo] [error] cannot collect guest $guest_stage metrics" \
				"$session_dir/guest-metrics.stderr"
			then
				die "cannot collect guest $guest_stage metrics"
			fi
		done
		die 'cannot collect guest metrics'
	fi
	[ -s "$evidence_dir/guest-metrics.tsv" ] ||
		die 'guest metrics are empty'

	memory_total_kib=$(guest_value "$evidence_dir/guest-metrics.tsv" \
		memory_total_kib) || die 'guest memory metric is invalid'
	filesystem_used_kib=$(guest_value "$evidence_dir/guest-metrics.tsv" \
		filesystem_used_kib) || die 'guest filesystem metric is invalid'
	filesystem_reserved_kib=$(guest_value "$evidence_dir/guest-metrics.tsv" \
		filesystem_reserved_kib) || die 'guest filesystem metric is invalid'
	package_count=$(guest_value "$evidence_dir/guest-metrics.tsv" \
		package_count) || die 'guest package metric is invalid'
	package_installed_bytes=$(guest_value \
		"$evidence_dir/guest-metrics.tsv" package_installed_bytes) ||
		die 'guest package metric is invalid'
	process_rss_sum_kib=$(guest_value "$evidence_dir/guest-metrics.tsv" \
		process_rss_sum_kib) || die 'guest process metric is invalid'
	process_skipped_count=$(guest_value "$evidence_dir/guest-metrics.tsv" \
		process_skipped_count) || die 'guest process metric is invalid'
	openrc_runlevel_link_count=$(guest_value \
		"$evidence_dir/guest-metrics.tsv" openrc_runlevel_link_count) ||
		die 'guest service metric is invalid'
	openrc_enabled_service_count=$(guest_value \
		"$evidence_dir/guest-metrics.tsv" openrc_enabled_service_count) ||
		die 'guest service metric is invalid'
	openrc_started_service_count=$(guest_value \
		"$evidence_dir/guest-metrics.tsv" openrc_started_service_count) ||
		die 'guest service metric is invalid'

	for guest_number in "$memory_total_kib" "$filesystem_used_kib" \
		"$filesystem_reserved_kib" "$package_count" \
		"$package_installed_bytes" "$process_rss_sum_kib" \
		"$process_skipped_count" "$openrc_runlevel_link_count" \
		"$openrc_enabled_service_count" "$openrc_started_service_count"
	do
		is_uint "$guest_number" || die 'guest metric is not an unsigned integer'
	done
	[ "$memory_total_kib" -ge 458752 ] &&
		[ "$memory_total_kib" -le 524288 ] ||
		die 'guest memory does not match the 512 MiB profile'
	[ "$process_skipped_count" -eq 0 ] ||
		die 'guest process measurement skipped an unreadable process'

	capture_guest_file "$evidence_dir/apk-installed.txt" \
		'doas cat /lib/apk/db/installed' ||
		die 'cannot capture the guest APK database'
	process_inventory_command=$(cat <<'EOF'
for status in /proc/[0-9]*/status; do
	[ -e "$status" ] || continue
	doas awk '
		$1 == "Name:" || $1 == "Pid:" ||
			$1 == "PPid:" || $1 == "Uid:" ||
			$1 == "VmRSS:" || $1 == "Kthread:" {
				print
			}
	' "$status" 2>/dev/null || :
done
EOF
) || die 'cannot prepare the guest process inventory'
	capture_guest_file "$evidence_dir/processes.txt" \
		"$process_inventory_command" ||
		die 'cannot capture the guest process inventory'
	capture_guest_file "$evidence_dir/services.txt" \
		'doas rc-status -a' ||
		die 'cannot capture the guest service inventory'
	capture_guest_file "$evidence_dir/world.txt" \
		'doas cat /etc/apk/world' ||
		die 'cannot capture the guest world file'
}

capture_workload() {
	container_digest=sha256:e0baf8c394150ac5a14925e179100519f5e37c53547f647acbd9f8eb3e5c4528
	container_reference=docker.io/library/alpine@$container_digest

	podman_pull_started=$(monotonic_ms) ||
		die 'cannot read the Podman pull clock'
	ssh_command 610 \
		"busybox timeout -s KILL 600 podman pull $container_reference" \
		> "$session_dir/podman-pull.log" \
		2> "$session_dir/podman-pull.stderr" ||
		die 'pinned Podman image pull failed'
	podman_pull_finished=$(monotonic_ms) ||
		die 'cannot read the Podman pull clock'
	podman_pull_duration_ms=$((podman_pull_finished - podman_pull_started))

	resolved_digest=$(ssh_command 30 \
		"podman image inspect --format '{{.Digest}}' $container_reference" \
		2> "$session_dir/podman-inspect.stderr") ||
		die 'cannot inspect the pinned Podman image'
	[ "$resolved_digest" = "$container_digest" ] ||
		die 'Podman resolved an unexpected image digest'

	podman_start_started=$(monotonic_ms) ||
		die 'cannot read the Podman start clock'
	ssh_command 130 \
		"busybox timeout -s KILL 120 podman run --pull=never --rm $container_reference true" \
		> "$session_dir/podman-start.log" \
		2> "$session_dir/podman-start.stderr" ||
		die 'pinned Podman workload failed'
	podman_start_finished=$(monotonic_ms) ||
		die 'cannot read the Podman start clock'
	podman_start_duration_ms=$((podman_start_finished - podman_start_started))

	printf '%s\n' \
		"schema${tab}ajo.baseline.workload.v1" \
		"reference${tab}$container_reference" \
		"expected_digest${tab}$container_digest" \
		"resolved_digest${tab}$resolved_digest" \
		"pull_timeout_seconds${tab}600" \
		"pull_status${tab}pass" \
		"pull_duration_ms${tab}$podman_pull_duration_ms" \
		"start_timeout_seconds${tab}120" \
		"start_status${tab}pass" \
		"start_duration_ms${tab}$podman_start_duration_ms" \
		> "$evidence_dir/workload.tsv" ||
		die 'cannot write workload evidence'
}

capture_nginx() {
	ssh_command 15 \
		'doas rc-service nginx status >/dev/null 2>&1' ||
		die 'nginx is not running'
	wget -T 5 -qO "$session_dir/nginx.body" \
		http://127.0.0.1:8080/ 2> "$session_dir/nginx.stderr" ||
		die 'nginx did not answer the HTTP probe'
	grep -Fq 'ajo deployment server' "$session_dir/nginx.body" ||
		die 'nginx returned unexpected content'

	nginx_started=$(monotonic_ms) ||
		die 'cannot read the nginx probe clock'
	# request expands in the child shell.
	# shellcheck disable=SC2016
	busybox timeout -s KILL 60 sh -c '
		request=0
		while [ "$request" -lt 100 ]; do
			wget -T 2 -qO /dev/null http://127.0.0.1:8080/ ||
				exit 1
			request=$((request + 1))
		done
	' > "$session_dir/nginx-probe.log" \
		2> "$session_dir/nginx-probe.stderr" ||
		die 'nginx request probe failed'
	nginx_finished=$(monotonic_ms) ||
		die 'cannot read the nginx probe clock'
	nginx_total_ms=$((nginx_finished - nginx_started))
	[ "$nginx_total_ms" -gt 0 ] ||
		die 'nginx request timing is invalid'
	nginx_mean_us=$((nginx_total_ms * 1000 / 100))
	nginx_requests_per_second=$((100 * 1000 / nginx_total_ms))
}

write_metrics() {
	printf '%s\n' \
		"schema${tab}ajo.baseline.metrics.v1" \
		"metric${tab}value${tab}unit" \
		"artifact_source_bytes${tab}$artifact_source_bytes${tab}bytes" \
		"artifact_qcow2_bytes${tab}$artifact_qcow2_bytes${tab}bytes" \
		"artifact_qcow2_allocated_bytes${tab}$artifact_qcow2_allocated_bytes${tab}bytes" \
		"artifact_qcow2_virtual_bytes${tab}$artifact_qcow2_virtual_bytes${tab}bytes" \
		"filesystem_used_kib${tab}$filesystem_used_kib${tab}KiB" \
		"filesystem_reserved_kib${tab}$filesystem_reserved_kib${tab}KiB" \
		"package_count${tab}$package_count${tab}count" \
		"package_installed_bytes${tab}$package_installed_bytes${tab}bytes" \
		"process_rss_sum_kib${tab}$process_rss_sum_kib${tab}KiB" \
		"openrc_runlevel_link_count${tab}$openrc_runlevel_link_count${tab}count" \
		"openrc_enabled_service_count${tab}$openrc_enabled_service_count${tab}count" \
		"openrc_started_service_count${tab}$openrc_started_service_count${tab}count" \
		"build_duration_ms${tab}$build_duration_ms${tab}ms" \
		"ssh_ready_duration_ms${tab}$ssh_ready_duration_ms${tab}ms" \
		"bootstrap_ready_duration_ms${tab}$bootstrap_ready_duration_ms${tab}ms" \
		"podman_pull_duration_ms${tab}$podman_pull_duration_ms${tab}ms" \
		"podman_start_duration_ms${tab}$podman_start_duration_ms${tab}ms" \
		"nginx_total_ms${tab}$nginx_total_ms${tab}ms" \
		"nginx_mean_us${tab}$nginx_mean_us${tab}us" \
		"nginx_requests_per_second${tab}$nginx_requests_per_second${tab}requests_per_second" \
		> "$evidence_dir/metrics.tsv"
}

write_budgets() {
	if (
		awk -F '\t' -v contract="$contract_file" \
			-v metrics="$evidence_dir/metrics.tsv" '
		FILENAME == contract {
			if ($1 == "meta" && $2 == "budgets_schema")
				schema = $3
			if ($1 == "metric") {
				count++
				name[count] = $2
				enforcement[$2] = $5
				comparator[$2] = $6
				limit[$2] = $7
			}
			next
		}
		FILENAME == metrics && FNR > 2 {
			actual[$1] = $2
		}
		END {
			if (!schema || !count) exit 2
			print "schema\t" schema
			print "metric\tenforcement\tcomparator\tlimit\tactual\tresult"
			for (row = 1; row <= count; row++) {
				key = name[row]
				if (!(key in actual)) exit 2
				if (comparator[key] == "le")
					result = actual[key] <= limit[key] ? "pass" : "fail"
				else if (comparator[key] == "ge")
					result = actual[key] >= limit[key] ? "pass" : "fail"
				else
					exit 2
				if (result == "fail" && enforcement[key] == "hard")
					hard_fail = 1
				print key "\t" enforcement[key] "\t" comparator[key] \
					"\t" limit[key] "\t" actual[key] "\t" result
			}
			print "result\t" (hard_fail ? "fail" : "pass")
			exit hard_fail ? 1 : 0
		}
		' "$contract_file" "$evidence_dir/metrics.tsv" \
			> "$evidence_dir/budgets.tsv"
	) 2>/dev/null
	then
		budget_result=0
	else
		budget_result=$?
	fi
	case $budget_result in
		0) ;;
		1) die 'a hard baseline budget was exceeded' ;;
		*) die 'cannot evaluate baseline budgets' ;;
	esac

	monitor_failures=$(awk -F '\t' '
		$2 == "monitor" && $6 == "fail" { count++ }
		END { print count + 0 }
	' "$evidence_dir/budgets.tsv" 2>/dev/null) ||
		die 'cannot inspect monitor budgets'
	if [ "$monitor_failures" -gt 0 ]; then
		warning 'one or more monitor budgets were exceeded'
	fi
}

write_manifest() {
	printf '%s\n' \
		"schema${tab}ajo.baseline.digitalocean.v3" \
		"contract_sha256${tab}$contract_sha256" \
		"source_commit${tab}$source_commit" \
		"source_tree${tab}$source_tree" \
		"provider${tab}digitalocean" \
		"profile${tab}ajo.baseline.digitalocean.phase2.v1" \
		"memory_mib${tab}512" \
		"cpu_count${tab}1" \
		"qemu_machine${tab}q35" \
		"qemu_acceleration${tab}kvm" \
		"artifact_source_sha256${tab}$artifact_source_sha256" \
		"artifact_qcow2_sha256${tab}$artifact_qcow2_sha256" \
		"repository_status${tab}pass" \
		"build_status${tab}pass" \
		"boot_status${tab}pass" \
		"first_boot_status${tab}pass" \
		"guest_metrics_status${tab}pass" \
		"workload_status${tab}pass" \
		"nginx_status${tab}pass" \
		"cleanup_status${tab}pass" \
		"budget_status${tab}pass" \
		"result${tab}pass" \
		> "$evidence_dir/manifest.tsv"
}

write_checksums() {
	required_list=$session_dir/required-files
	(
		awk -F '\t' '
			$1 == "file" && $2 == "required" &&
				$3 != "checksums.sha256" { print $3 }
		' "$contract_file" > "$required_list"
	) 2>/dev/null ||
		die 'cannot read the required evidence set'
	{ : > "$evidence_dir/checksums.sha256"; } 2>/dev/null ||
		die 'cannot initialize evidence checksums'
	while IFS= read -r required_file; do
		[ -n "$required_file" ] || die 'contract contains an empty file name'
		[ -f "$evidence_dir/$required_file" ] &&
			[ ! -L "$evidence_dir/$required_file" ] ||
			die 'required baseline evidence is missing'
		(
			CDPATH='' cd -- "$evidence_dir" &&
				sha256sum "$required_file"
		) 2>/dev/null >> "$evidence_dir/checksums.sha256" ||
			die 'cannot checksum baseline evidence'
	done < "$required_list"
}

write_commit() {
	commit_target=$1
	printf '%s\n' \
		"schema${tab}ajo.baseline.commit.v1" \
		"result${tab}pass" \
		"checksums_sha256${tab}$checksums_sha256" \
		> "$commit_target"
}

publish_evidence() {
	critical_section=true
	output_parent_is_same ||
		die 'baseline output parent changed before publication'
	mkdir -m 700 -- "$output_dir" 2>/dev/null ||
		die 'cannot reserve the baseline output directory'
	output_created=true
	output_identity=$(path_identity "$output_dir" 0 700) ||
		die 'baseline output directory has unsafe ownership or mode'
	finish_critical

	while IFS= read -r required_file; do
		[ -n "$required_file" ] || die 'contract contains an empty file name'
		cp -- "$evidence_dir/$required_file" \
			"$output_dir/$required_file" 2>/dev/null ||
			die 'cannot copy baseline evidence'
	done < "$session_dir/required-files"
	cp -- "$evidence_dir/checksums.sha256" \
		"$output_dir/checksums.sha256" 2>/dev/null ||
		die 'cannot copy the evidence checksum index'
	(
		CDPATH='' cd -- "$output_dir" &&
			sha256sum -c checksums.sha256 >/dev/null
	) 2>/dev/null ||
		die 'published baseline evidence changed during copy'

	critical_section=true
	write_commit "$output_dir/commit.tsv" 2>/dev/null ||
		die 'cannot commit the baseline evidence'
	finish_critical
	"$verifier_file" "$output_dir" ||
		die 'published baseline evidence failed independent verification'

	while IFS= read -r required_file; do
		[ -n "$required_file" ] || die 'contract contains an empty file name'
		chown "$gate_uid:$gate_gid" \
			"$output_dir/$required_file" 2>/dev/null ||
			die 'cannot deliver baseline evidence to the operator'
	done < "$session_dir/required-files"
	chown "$gate_uid:$gate_gid" "$output_dir/checksums.sha256" \
		"$output_dir/commit.tsv" 2>/dev/null ||
		die 'cannot deliver baseline controls to the operator'

	remove_session 2>/dev/null ||
		die 'cannot remove the private baseline session before delivery'

	critical_section=true
	output_parent_is_same ||
		die 'baseline output parent changed before delivery'
	current_identity=$(path_identity "$output_dir" 0 700) ||
		die 'baseline output directory changed before delivery'
	[ "$current_identity" = "$output_identity" ] ||
		die 'baseline output directory changed before delivery'
	trap '' HUP INT TERM
	[ -z "$pending_signal" ] || finish_critical
	chown "$gate_uid:$gate_gid" "$output_dir" 2>/dev/null ||
		die 'cannot deliver the baseline directory to the operator'
	output_committed=true
	critical_section=false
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
script_dir=$(CDPATH='' cd -- "$script_dir" 2>/dev/null &&
	pwd -P 2>/dev/null) ||
	die 'cannot resolve the baseline module directory'
repo_root=$(CDPATH='' cd -- "$script_dir/.." 2>/dev/null &&
	pwd -P 2>/dev/null) ||
	die 'cannot resolve the repository root'
[ "$script_dir" = "$repo_root/test" ] ||
	die 'baseline module is not under the repository test directory'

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

[ "$(id -u)" -eq 0 ] ||
	die 'baseline execution requires root'
operator=${DOAS_USER:-}
case $operator in
	''|root|-*|*[!A-Za-z0-9_.-]*)
		die 'baseline execution requires a non-root doas operator'
		;;
esac
for early_command in env git id setpriv stat; do
	command -v "$early_command" >/dev/null 2>&1 ||
		die "required command not found: $early_command"
done
gate_uid=$(id -u "$operator" 2>/dev/null) ||
	die 'cannot resolve the baseline operator uid'
gate_gid=$(id -g "$operator" 2>/dev/null) ||
	die 'cannot resolve the baseline operator gid'
checkout_uid=$(stat -c '%u' -- "$repo_root" 2>/dev/null) ||
	die 'cannot inspect repository ownership'
for gate_value in "$gate_uid" "$gate_gid" "$checkout_uid"; do
	is_uint "$gate_value" ||
		die 'baseline operator identity is invalid'
done
[ "$gate_uid" -gt 0 ] && [ "$gate_gid" -gt 0 ] &&
	[ "$gate_uid" = "$checkout_uid" ] ||
	die 'baseline checkout must belong to the non-root doas operator'

verified_repo_root=$(repo_git rev-parse --show-toplevel 2>/dev/null) ||
	die 'cannot verify the repository root'
[ "$verified_repo_root" = "$repo_root" ] ||
	die 'baseline source path is not the repository root'

resolve_output "$3" ||
	die 'baseline output must be a new safe directory'
case $output_dir/ in
	"$repo_root/"*) die 'baseline output must be outside the repository' ;;
esac

require_commands \
	apk ash awk base64 basename blkid blockdev bzip2 bunzip2 busybox cat \
	chmod chown chroot cmp cp date dd df env find git grep head id ip ln mkdir \
	mkfs.ext4 mkfs.vfat mktemp modprobe mount mv partx php qemu-img \
	qemu-nbd qemu-system-x86_64 rm rmdir sed setpriv sfdisk sha256sum \
	shellcheck sleep sort ssh ssh-keygen stat sync tar tr umount wget ||
	exit 1
[ -x /sbin/apk.static ] && [ -f /sbin/apk.static ] &&
	[ ! -L /sbin/apk.static ] ||
	die 'required executable is unavailable: /sbin/apk.static'
[ -c /dev/kvm ] && [ -r /dev/kvm ] && [ -w /dev/kvm ] ||
	die 'the dedicated builder must expose writable KVM'

checkout_contract_file=$script_dir/baseline-contract.tsv
checkout_verifier_file=$script_dir/baseline-verify.sh
for required_path in "$repo_root/check.sh" "$repo_root/measure.sh" \
	"$script_dir/guest-metrics.sh" "$checkout_verifier_file"
do
	[ -f "$required_path" ] && [ ! -L "$required_path" ] &&
		[ -x "$required_path" ] ||
		die 'a required baseline executable is unavailable'
done
[ -f "$checkout_contract_file" ] && [ ! -L "$checkout_contract_file" ] ||
	die 'baseline contract is unavailable'

repository_changes=$(repo_git status --porcelain \
	--untracked-files=all 2>/dev/null) ||
	die 'cannot inspect the repository state'
[ -z "$repository_changes" ] ||
	die 'baseline requires a clean repository'
source_commit=$(repo_git rev-parse --verify \
	'HEAD^{commit}' 2>/dev/null) ||
	die 'cannot resolve the source commit'
source_tree=$(repo_git rev-parse --verify \
	"$source_commit^{tree}" 2>/dev/null) ||
	die 'cannot resolve the source tree'
case $source_commit:$source_tree in
	*[!0-9a-f:]*|:*|*:|*:*:*) die 'source provenance is invalid' ;;
esac
{ [ "${#source_commit}" -eq 40 ] || [ "${#source_commit}" -eq 64 ]; } &&
	[ "${#source_commit}" -eq "${#source_tree}" ] ||
	die 'source provenance has an invalid object identifier'

pending_signal=
critical_section=false
session_created=false
session_dir=
session_identity=
output_created=false
output_identity=
output_parent_identity=
output_committed=false
metadata_alias_owned=false
php_pid=
php_start=
qemu_pid=
qemu_start=
trusted_output_parent ||
	die 'baseline output parent must be root-owned and non-writable or sticky'
trap cleanup EXIT
trap 'signal_handler 129' HUP
trap 'signal_handler 130' INT
trap 'signal_handler 143' TERM

critical_section=true
umask 077
session_dir=$(mktemp -d /tmp/ajo-baseline.XXXXXX 2>/dev/null) ||
	die 'cannot create the private baseline session'
session_created=true
case $session_dir in
	/tmp/ajo-baseline.*) ;;
	*) die 'mktemp returned an unsafe baseline session path' ;;
esac
chmod 700 "$session_dir" 2>/dev/null ||
	die 'cannot secure the private baseline session'
session_identity=$(path_identity "$session_dir" 0 700) ||
	die 'baseline session has unsafe ownership or mode'
finish_critical

evidence_dir=$session_dir/evidence
source_root=$session_dir/source
mkdir -m 700 "$evidence_dir" "$source_root" 2>/dev/null ||
	die 'cannot initialize the private baseline session'
tab=$(printf '\tX')
tab=${tab%X}

run_repository_gate > "$evidence_dir/repository-check.log" 2>&1 ||
	die 'repository gate failed'

repo_git archive --format=tar "$source_commit" \
	> "$session_dir/source.tar" 2>/dev/null ||
	die 'cannot archive the baseline source'
tar -xf "$session_dir/source.tar" -C "$source_root" 2>/dev/null ||
	die 'cannot extract the baseline source'
rm -f -- "$session_dir/source.tar" 2>/dev/null ||
	die 'cannot remove the baseline source archive'

contract_file=$source_root/test/baseline-contract.tsv
verifier_file=$source_root/test/baseline-verify.sh
[ -f "$contract_file" ] && [ ! -L "$contract_file" ] ||
	die 'sealed baseline contract is unavailable'
[ -f "$verifier_file" ] && [ ! -L "$verifier_file" ] &&
	[ -x "$verifier_file" ] ||
	die 'sealed baseline verifier is unavailable'
contract_sha256=$(sha256_file "$contract_file") ||
	die 'cannot checksum the sealed baseline contract'

capture_builder_state "$session_dir/builder-before.tsv" 2>/dev/null ||
	die 'cannot inspect builder resources before the build'
build_started=$(monotonic_ms) ||
	die 'cannot read the build start clock'
if (
	umask 022 &&
	CDPATH='' cd -- "$source_root" &&
		./build.sh digitalocean
) > "$evidence_dir/build.log" 2>&1
then
	build_command_status=0
else
	build_command_status=$?
fi
build_finished=$(monotonic_ms) ||
	die 'cannot read the build finish clock'
build_duration_ms=$((build_finished - build_started))
capture_builder_state "$session_dir/builder-after.tsv" 2>/dev/null ||
	die 'cannot inspect builder resources after the build'
cmp -s "$session_dir/builder-before.tsv" \
	"$session_dir/builder-after.tsv" ||
	die 'build changed NBD, mount, or temporary resource state'
[ "$build_command_status" -eq 0 ] ||
	die 'DigitalOcean image build failed'

compressed_count=0
compressed_path=
for build_output in "$source_root"/ajo-digitalocean-*.qcow2.bz2; do
	[ -f "$build_output" ] && [ ! -L "$build_output" ] || continue
	compressed_count=$((compressed_count + 1))
	compressed_path=$build_output
done
[ "$compressed_count" -eq 1 ] ||
	die 'build did not produce exactly one compressed DigitalOcean image'
qcow2_path=${compressed_path%.bz2}
[ -f "$qcow2_path" ] && [ ! -L "$qcow2_path" ] ||
	die 'build did not preserve the matching pristine qcow2'
qcow2_count=0
for build_output in "$source_root"/ajo-digitalocean-*.qcow2; do
	[ -f "$build_output" ] && [ ! -L "$build_output" ] || continue
	qcow2_count=$((qcow2_count + 1))
done
[ "$qcow2_count" -eq 1 ] ||
	die 'build produced an ambiguous pristine qcow2 set'

bunzip2 -kc -- "$compressed_path" \
	> "$session_dir/decompressed.qcow2" 2>/dev/null ||
	die 'cannot decompress the DigitalOcean artifact'
cmp -s "$session_dir/decompressed.qcow2" "$qcow2_path" ||
	die 'compressed artifact does not match the pristine qcow2'
rm -f -- "$session_dir/decompressed.qcow2" 2>/dev/null ||
	die 'cannot remove decompression evidence'

qemu-img info --output=json "$qcow2_path" \
	> "$session_dir/qemu-info.json" 2>/dev/null ||
	die 'cannot inspect the pristine qcow2'
[ "$(qemu_info_format "$session_dir/qemu-info.json")" = qcow2 ] ||
	die 'DigitalOcean artifact is not qcow2'
artifact_qcow2_virtual_bytes=$(qemu_info_number \
	"$session_dir/qemu-info.json" virtual-size) ||
	die 'cannot read qcow2 virtual size'
artifact_qcow2_allocated_bytes=$(qemu_info_number \
	"$session_dir/qemu-info.json" actual-size) ||
	die 'cannot read qcow2 allocated size'
artifact_source_bytes=$(stat -c %s -- "$compressed_path" 2>/dev/null) ||
	die 'cannot read compressed artifact size'
artifact_qcow2_bytes=$(stat -c %s -- "$qcow2_path" 2>/dev/null) ||
	die 'cannot read qcow2 file size'
artifact_source_sha256=$(sha256_file "$compressed_path") ||
	die 'cannot checksum the compressed artifact'
artifact_qcow2_sha256=$(sha256_file "$qcow2_path") ||
	die 'cannot checksum the pristine qcow2'

"$source_root/measure.sh" host \
	> "$evidence_dir/builder-metrics.txt" 2>/dev/null ||
	die 'cannot collect builder metrics'

ssh_private_key=$session_dir/id_ed25519
known_hosts=$session_dir/known_hosts
{ : > "$known_hosts"; } 2>/dev/null ||
	die 'cannot initialize the ephemeral SSH host database'
ssh-keygen -q -t ed25519 -N '' -C ajo-baseline \
	-f "$ssh_private_key" 2>/dev/null ||
	die 'cannot generate the ephemeral baseline SSH key'
IFS=' ' read -r ssh_key_type ssh_key_data ssh_key_comment \
	< "$ssh_private_key.pub" ||
	die 'cannot read the ephemeral baseline SSH key'
[ "$ssh_key_type" = ssh-ed25519 ] && [ -n "$ssh_key_data" ] ||
	die 'ephemeral baseline SSH key is invalid'
[ "$ssh_key_comment" = ajo-baseline ] ||
	die 'ephemeral baseline SSH key has an unexpected comment'
case $ssh_key_data in
	*[!A-Za-z0-9+/=]*) die 'ephemeral baseline SSH key is invalid' ;;
esac
ssh_public_key="$ssh_key_type $ssh_key_data"

start_metadata
start_qemu
wait_for_ssh ||
	die 'guest SSH did not become ready'
wait_for_first_boot ||
	die 'guest first boot did not complete'
verify_first_boot ||
	die 'guest first-boot identity or SSH authorization is invalid'
sleep 5
capture_guest_metrics
capture_workload
capture_nginx

stop_owned_process "$qemu_pid" "$qemu_start" ||
	die 'cannot stop the owned QEMU process'
qemu_pid=
qemu_start=
stop_owned_process "$php_pid" "$php_start" ||
	die 'cannot stop the owned metadata process'
php_pid=
php_start=
remove_metadata_alias ||
	die 'cannot remove the owned metadata address'

write_metrics 2>/dev/null ||
	die 'cannot write baseline metrics'
write_budgets
write_manifest 2>/dev/null ||
	die 'cannot write the baseline manifest'
write_checksums
checksums_sha256=$(sha256_file "$evidence_dir/checksums.sha256") ||
	die 'cannot checksum the evidence index'
write_commit "$evidence_dir/commit.tsv" 2>/dev/null ||
	die 'cannot stage the evidence commit'
"$verifier_file" "$evidence_dir" ||
	die 'staged baseline evidence failed independent verification'

publish_evidence
