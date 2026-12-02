#!/bin/sh
set -eu

LC_ALL=C
PATH=/usr/sbin:/usr/bin:/sbin:/bin
export LC_ALL PATH

session_dir=
session_identity=
serial_log=
failure_clone=
qemu_pid=
qemu_identity=
qemu_running=false
qemu_wait_status=
boot_duration_ms=
# The login prompt follows local.d, which installs the admin on a first boot.
boot_timeout_ms=180000
boot_settle_seconds=2
metadata_hostname=ajo-server
metadata_authorized_key_count=1
metadata_requests_union=
# Guest forwards bind loopback only, so nothing outside this machine reaches a
# booted test guest. HTTP ingress:
ingress_port=18080
# SSH commands on the running guest, with the Owner key the IMDS fixture supplies:
command_port=18022
# TLS, refused by the baked default server until a certificate exists:
tls_port=18443
boot_live_hook=
# A boot that stops at this console line instead of the login prompt.
boot_stop_marker=
# Declared here because the assertion that reads it on failure runs whether or
# not the probe that writes it ever did.
probe_exchange=
host_growth_occurred_value=
host_filesystem_size_bytes_value=

log() {
	printf '[ajo] %s\n' "$*"
}

error() {
	printf '[ajo] [error] %s\n' "$*" >&2
}

# Only a monitor budget uses this. A hard one dies.
warning() {
	printf '[ajo] [warning] %s\n' "$*" >&2
}

usage_error() {
	error 'usage: ./tests/smoke.sh RELEASE_DIR'
	exit 2
}

die() {
	error "$*"
	exit 1
}

path_identity() {
	identity_path=$1
	if [ ! -e "$identity_path" ] || [ -L "$identity_path" ]; then
		return 1
	fi
	stat -c '%d:%i:%F' -- "$identity_path" 2>/dev/null
}

monotonic_ms() {
	awk '
		NR == 1 && $1 ~ /^[0-9]+[.][0-9]+$/ {
			split($1, part, ".")
			fraction = substr(part[2] "000", 1, 3)
			print (part[1] * 1000) + fraction
			found = 1
		}
		END { exit found ? 0 : 1 }
	' /proc/uptime
}

qemu_is_owned() {
	[ "$qemu_running" = true ] || return 1
	current_qemu_identity=$(path_identity "/proc/$qemu_pid") || return 1
	[ "$current_qemu_identity" = "$qemu_identity" ]
}

qemu_is_zombie() {
	awk '
		$1 == "State:" && $2 == "Z" { found = 1 }
		END { exit found ? 0 : 1 }
	' "/proc/$qemu_pid/status" 2>/dev/null
}

reap_qemu() {
	qemu_wait_status=0
	if wait "$qemu_pid"; then
		qemu_wait_status=0
	else
		qemu_wait_status=$?
	fi
	qemu_running=false
	qemu_pid=
	qemu_identity=
}

stop_qemu() {
	[ "$qemu_running" = true ] || return 0
	if qemu_is_owned; then
		if ! kill "$qemu_pid" 2>/dev/null; then
			if qemu_is_owned; then
				return 1
			fi
		fi
	elif [ -e "/proc/$qemu_pid" ]; then
		return 1
	fi
	reap_qemu
}

remove_session() {
	[ -n "$session_dir" ] || return 0
	case $session_dir in
		/tmp/ajo-smoke.??????) ;;
		*) return 1 ;;
	esac
	current_session_identity=$(path_identity "$session_dir") || return 1
	[ "$current_session_identity" = "$session_identity" ] || return 1
	rm -rf -- "$session_dir" || return 1
	session_dir=
	session_identity=
}

cleanup() {
	cleanup_status=$?
	trap - EXIT HUP INT TERM
	set +e
	if [ "$cleanup_status" -ne 0 ] &&
		[ -n "$serial_log" ] &&
		[ -f "$serial_log" ] &&
		[ ! -L "$serial_log" ]
	then
		error "last 40 lines of $failure_clone serial log follow"
		if serial_tail=$(tail -n 40 -- "$serial_log"); then
			if [ -n "$serial_tail" ]; then
				while IFS= read -r serial_line ||
					[ -n "$serial_line" ]
				do
					printf '[ajo] [error] [serial] %s\n' \
						"$serial_line" >&2
				done <<EOF
$serial_tail
EOF
			fi
		else
			error 'cannot read the serial log'
			cleanup_status=1
		fi
	fi
	stop_qemu || {
		error 'refusing to stop a process not proven to be the owned QEMU'
		cleanup_status=1
	}
	remove_session || {
		error 'cannot remove the owned smoke-test session'
		cleanup_status=1
	}
	exit "$cleanup_status"
}

require_commands() {
	missing_commands=
	for required_command in "$@"; do
		if ! command -v "$required_command" >/dev/null 2>&1; then
			missing_commands="$missing_commands $required_command"
		fi
	done
	[ -z "$missing_commands" ] ||
		die "required commands not found:$missing_commands"
}

assert_log_contains() {
	assertion_message=$1
	assertion_pattern=$2
	if ! grep -Fq -- "$assertion_pattern" "$serial_log"; then
		die "$assertion_message"
	fi
}

assert_log_contains_both() {
	assertion_message=$1
	first_pattern=$2
	second_pattern=$3
	if ! grep -Fq -- "$first_pattern" "$serial_log"; then
		die "$assertion_message"
	fi
	if ! grep -Fq -- "$second_pattern" "$serial_log"; then
		die "$assertion_message"
	fi
}

assert_log_absent() {
	assertion_message=$1
	assertion_pattern=$2
	if ! grep -Fq -- 'ajo-server login:' "$serial_log"; then
		die 'cannot assert absent log content before the terminal login marker'
	fi
	if grep -Fq -- "$assertion_pattern" "$serial_log"; then
		die "$assertion_message"
	fi
}

assert_boot_requests() {
	request_label=$1
	request_audit=$2
	expected_boot_requests=$3
	if [ ! -f "$request_audit" ] || [ -L "$request_audit" ]; then
		die "$request_label metadata request audit is unavailable"
	fi
	if [ ! -s "$request_audit" ]; then
		die "$request_label requested no metadata at all"
	fi
	if ! observed_boot_requests=$(sort -u -- "$request_audit"); then
		die "cannot read $request_label metadata request audit"
	fi
	if [ "$observed_boot_requests" != "$expected_boot_requests" ]; then
		die "$request_label metadata request set does not match the expected leaves"
	fi
}

assert_boot_request_count() {
	request_count_label=$1
	request_count_audit=$2
	expected_request_count=$3
	if ! grep -Fq -- 'ajo-server login:' "$serial_log"; then
		die 'cannot count metadata requests before the terminal login marker'
	fi
	if [ ! -f "$request_count_audit" ] || [ -L "$request_count_audit" ]; then
		die "$request_count_label metadata request audit is unavailable"
	fi
	if ! observed_request_count=$(
		awk 'END { print NR }' "$request_count_audit"
	); then
		die "cannot count $request_count_label metadata requests"
	fi
	if [ "$observed_request_count" != "$expected_request_count" ]; then
		die "$request_count_label metadata request count does not match the expected retries"
	fi
}

assert_boot_requests_sorted() {
	sorted_request_label=$1
	sorted_request_audit=$2
	expected_sorted_requests=$3
	if ! grep -Fq -- 'ajo-server login:' "$serial_log"; then
		die 'cannot compare metadata requests before the terminal login marker'
	fi
	if [ ! -f "$sorted_request_audit" ] || [ -L "$sorted_request_audit" ]; then
		die "$sorted_request_label metadata request audit is unavailable"
	fi
	if [ ! -s "$sorted_request_audit" ]; then
		die "$sorted_request_label requested no metadata at all"
	fi
	if ! observed_sorted_requests=$(sort -- "$sorted_request_audit"); then
		die "cannot read $sorted_request_label metadata request audit"
	fi
	if [ "$observed_sorted_requests" != "$expected_sorted_requests" ]; then
		die "$sorted_request_label metadata requests do not match the expected requests and retries"
	fi
}

assert_service_not_started() {
	service_name=$1
	if ! grep -Fq -- 'ajo-server login:' "$serial_log"; then
		die 'cannot assert an unstarted service before the terminal login marker'
	fi
	if awk -v service="$service_name" '
		{
			line = tolower($0)
			if (index(line, "starting") && index(line, service))
				found = 1
		}
		END { exit found ? 0 : 1 }
	' "$serial_log"
	then
		die "$service_name started unexpectedly"
	fi
}

assert_service_started() {
	service_name=$1
	if ! awk -v service="$service_name" '
		{
			line = tolower($0)
			if (index(line, "starting") && index(line, service))
				found = 1
		}
		END { exit found ? 0 : 1 }
	' "$serial_log"
	then
		die "$service_name did not start"
	fi
}

assert_identity_shape() {
	identity_label=$1
	identity_machine_id=$2
	identity_fingerprint=$3
	if ! grep -Fq -- 'ajo-server login:' "$serial_log"; then
		die 'cannot assert identity shape before the terminal login marker'
	fi
	case $identity_machine_id in
		''|*[!0-9a-f]*)
			die "$identity_label reported a malformed machine-id"
			;;
	esac
	if [ "${#identity_machine_id}" -ne 32 ]; then
		die "$identity_label reported a malformed machine-id"
	fi
	case $identity_fingerprint in
		SHA256:*) fingerprint_body=${identity_fingerprint#SHA256:} ;;
		*) die "$identity_label reported a malformed host-key fingerprint" ;;
	esac
	case $fingerprint_body in
		''|*[!A-Za-z0-9+/=]*)
			die "$identity_label reported a malformed host-key fingerprint"
			;;
	esac
}

read_console_result() {
	result_log=$1
	if ! console_fields=$(
		awk '
			{
				line = $0
				sub(/\r$/, "", line)
				position = index(line, "[ajo] result=")
				if (!position)
					next
				seen++
				line = substr(line, position)
				if (line !~ /^\[ajo\] result=[^ ]* machine_id=[^ ]* host_key_fingerprint=[^ ]* hostname=[^ ]* authorized_key_count=[^ ]*$/) {
					invalid = 1
					next
				}
				if (split(line, field, " ") != 6) {
					invalid = 1
					next
				}
				result = field[2]
				machine = field[3]
				fingerprint = field[4]
				hostname = field[5]
				key_count = field[6]
				sub(/^result=/, "", result)
				sub(/^machine_id=/, "", machine)
				sub(/^host_key_fingerprint=/, "", fingerprint)
				sub(/^hostname=/, "", hostname)
				sub(/^authorized_key_count=/, "", key_count)
			}
			END {
				if (seen != 1 || invalid)
					exit 1
				printf "%s|%s|%s|%s|%s\n",
					result, machine, fingerprint, hostname, key_count
			}
		' "$result_log"
	); then
		die "$failure_clone did not print exactly one valid first-boot result line"
	fi
	console_result_value=${console_fields%%|*}
	console_fields=${console_fields#*|}
	console_machine_id_value=${console_fields%%|*}
	console_fields=${console_fields#*|}
	console_fingerprint_value=${console_fields%%|*}
	console_fields=${console_fields#*|}
	console_hostname_value=${console_fields%%|*}
	console_authorized_key_count_value=${console_fields#*|}
}

read_host_ready() {
	host_ready_log=$1
	if ! host_ready_fields=$(
		awk '
			{
				line = $0
				sub(/\r$/, "", line)
				position = index(line, "[ajo] host-ready ")
				if (!position)
					next
				seen++
				line = substr(line, position)
				if (line !~ /^\[ajo\] host-ready growth_occurred=(yes|no) filesystem_size_bytes=[1-9][0-9]*$/) {
					invalid = 1
					next
				}
				if (split(line, field, " ") != 4) {
					invalid = 1
					next
				}
				growth = field[3]
				filesystem_size = field[4]
				sub(/^growth_occurred=/, "", growth)
				sub(/^filesystem_size_bytes=/, "", filesystem_size)
			}
			END {
				if (seen != 1 || invalid)
					exit 1
				print growth "|" filesystem_size
			}
		' "$host_ready_log"
	); then
		die "$failure_clone did not print exactly one valid host-ready line"
	fi
	host_growth_occurred_value=${host_ready_fields%%|*}
	host_filesystem_size_bytes_value=${host_ready_fields#*|}
}

assert_access_result() {
	result_label=$1
	result_log=$2
	if [ "$console_hostname_value" != "$metadata_hostname" ]; then
		die "$result_label reported an unexpected applied hostname"
	fi
	if [ "$console_authorized_key_count_value" != \
		"$metadata_authorized_key_count" ]
	then
		die "$result_label reported an unexpected authorized-key count"
	fi
	# Substring, not whole-line: OpenRC's ebegin leaves
	# " * Establish Ajo host identity and Owner access ..." on the same line as
	# the module's first output, and the console line also carries a trailing CR.
	if ! grep -Fq -- \
		"[ajo] access-ready hostname=$metadata_hostname authorized_key_count=$metadata_authorized_key_count" \
		"$result_log"
	then
		die "$result_label did not report access-ready"
	fi
	if ! grep -Fq -- \
		'[ajo] resource-boundaries-ready cgroup=memory,cpu,pids quota=project storage_floor=measured' \
		"$result_log"
	then
		die "$result_label did not report cgroup and storage-floor readiness"
	fi
	if ! awk '
		{
			line = $0
			sub(/\r$/, "", line)
			if (index(line, "[ajo] access-ready"))
				access_ready = NR
			if (index(line, "[ajo] resource-boundaries-ready"))
				boundaries_ready = NR
			if (index(line, "[ajo] host-ready"))
				host_ready = NR
		}
		END {
			exit access_ready && boundaries_ready && host_ready &&
				access_ready < boundaries_ready &&
				boundaries_ready < host_ready ? 0 : 1
		}
	' "$result_log"
	then
		die "$result_label did not order access, resource boundaries and host-ready"
	fi
}

# A tenant must not reach IMDS. Every boot that reached access-ready prints the
# seal on the console, right after access. It drops only uid 1000, because first
# boot re-reads IMDS as root on every boot.
assert_metadata_sealed() {
	seal_label=$1
	seal_log=$2
	if ! grep -Fq -- 'ajo-server login:' "$seal_log"; then
		die "cannot judge $seal_label metadata seal before the terminal login marker"
	fi
	# Substring, not whole-line: OpenRC's ebegin shares the line, and the console
	# carries a trailing CR.
	if ! grep -Fq -- \
		'[ajo] metadata-sealed uid=1000 address=169.254.169.254' "$seal_log"
	then
		die "$seal_label did not seal the metadata route"
	fi
	# The seal is the first step after access, so no later step (growth,
	# boundaries, ready state, ingress) can degrade the host with it open.
	if ! awk '
		{
			line = $0
			sub(/\r$/, "", line)
			if (index(line, "[ajo] access-ready")) access_ready = NR
			if (index(line, "[ajo] metadata-sealed")) sealed = NR
			if (!later && (index(line, "[ajo] resource-boundaries-ready") ||
				index(line, "[ajo] ingress-ready") ||
				index(line, "[ajo] host-ready")))
				later = NR
		}
		END {
			exit access_ready && sealed && access_ready < sealed &&
				(!later || sealed < later) ? 0 : 1
		}
	' "$seal_log"
	then
		die "$seal_label did not seal the metadata route right after access-ready"
	fi
}

# A boot that degraded before access-ready has no Owner access, no tenant and
# nothing to seal.
assert_metadata_not_sealed() {
	unsealed_label=$1
	unsealed_log=$2
	if grep -Fq -- '[ajo] access-ready' "$unsealed_log"; then
		die "$unsealed_label reached access-ready, so it must be sealed"
	fi
	if grep -Fq -- '[ajo] metadata-sealed' "$unsealed_log"; then
		die "$unsealed_label sealed the metadata route before access-ready"
	fi
}

# An unknown Host and a direct-IP request must not select an App. The cases go
# over :80, where nginx judges the Host header (on :443 SNI refuses first); 444
# answers with no status line, so only the named vhost produces a response.
# ingress_request <host> <output> [<path>]
ingress_request() {
	request_host=$1
	request_output=$2
	request_path=${3-/}
	set +e
	wget --quiet --tries=1 --timeout=10 --max-redirect=0 \
		--header="Host: $request_host" \
		--server-response \
		--output-document=/dev/null \
		"http://127.0.0.1:$ingress_port$request_path" > "$request_output" 2>&1
	ingress_status=$?
	set -e
}

# One TLS round trip to the guest under an explicit SNI, carrying the HTTP
# exchange inside it. Two questions in one handshake, because a second handshake
# could be answered by a different server block: which certificate this name is
# served, and what the block behind it answers.
#
# openssl rather than wget, for the same reason the refusals above go over :80 --
# an unknown name has to be asked at the TLS layer, and wget cannot separate the
# SNI it sends from the host it connects to.
#
# -ign_eof or the request is never answered: without it openssl shuts the
# connection down the moment the request has been written, and the response is
# read by nobody. The timeout is the guard for the other direction, a peer that
# accepts and then says nothing; a hang here would cost the whole suite.
# tls_probe <name> [<path>]
tls_probe() {
	probe_name=$1
	probe_path=${2-/}
	tls_probe_fingerprint=
	tls_probe_status_line=
	probe_log=$session_dir/tls-probe
	probe_cert=$session_dir/tls-probe.pem
	set +e
	timeout 20 openssl s_client -connect "127.0.0.1:$tls_port" \
		-servername "$probe_name" -showcerts \
		< /dev/null > "$probe_log" 2>&1
	tls_probe_status=$?
	set -e
	[ "$tls_probe_status" -eq 0 ] || return 0
	# The first block only. -showcerts prints the chain, and the leaf is what the
	# name was served.
	awk '
		!opened && $0 == "-----BEGIN CERTIFICATE-----" { opened = 1 }
		opened && !closed { print }
		opened && $0 == "-----END CERTIFICATE-----" { closed = 1 }
		END { exit closed ? 0 : 1 }
	' "$probe_log" > "$probe_cert" || return 0
	tls_probe_fingerprint=$(
		openssl x509 -in "$probe_cert" -noout -fingerprint -sha256 2>/dev/null
	) || tls_probe_fingerprint=

	# A second connection for the exchange, deliberately. The first one asks what
	# certificate the name is served and has to stay a pure handshake -- an
	# unknown name has no request to make. Mixing the two into one s_client also
	# put the session dump between the request and the answer, and the answer
	# never arrived at all: -quiet is what makes s_client relay rather than
	# narrate, and the request goes in on its own descriptor.
	probe_exchange=$session_dir/tls-exchange
	set +e
	printf 'GET %s HTTP/1.1\r\nHost: %s\r\nConnection: close\r\n\r\n' \
		"$probe_path" "$probe_name" |
		timeout 20 openssl s_client -connect "127.0.0.1:$tls_port" \
			-servername "$probe_name" -quiet -ign_eof \
			> "$probe_exchange" 2>&1
	set -e
	tls_probe_status_line=$(
		awk '
			/^HTTP\// {
				line = $0
				sub(/\r$/, "", line)
				print line
				exit
			}
		' "$probe_exchange"
	)
}

# The one place the SSH client is configured, so a login that should work and a
# login that must not differ only in what they are trying to prove. Never
# interactive, never prompting, and never writing a host key anywhere shared.
guest_ssh() {
	if ! guest_ssh_output=$(
		ssh -p "$command_port" \
			-o StrictHostKeyChecking=no \
			-o UserKnownHostsFile="$session_dir/guest-known-hosts" \
			-o BatchMode=yes -o ConnectTimeout=10 \
			"$@" 2>&1
	)
	then
		# A refused connection is a result to be judged, not a reason to abort:
		# two of the callers below are here precisely to be refused, and the
		# text that comes back is the evidence they read.
		:
	fi
	printf '%s' "$guest_ssh_output"
}

# Runs one command on the live guest as the Owner, with the key the metadata
# fixture handed it.
guest_run() {
	guest_ssh -i "$owner_key" ajo-ops@127.0.0.1 "$1"
}

# The floor says key-only SSH access; until now that was armed by the directives
# in sshd_config rather than by anybody logging in.
assert_owner_can_log_in() {
	login_label=$1
	attempt=1
	while [ "$attempt" -le 12 ]; do
		case $(guest_run 'printf AJO-IN') in
			*AJO-IN*) return 0 ;;
		esac
		attempt=$((attempt + 1))
		sleep 2
	done
	die "$login_label did not accept the Owner key over SSH"
}

# A mounted guest proves the free-block and free-inode admission decision with
# the same helper deploy and backup call. The deploy requirement includes the
# whole tenant quota before its delivery headroom.
assert_storage_floor() {
	storage_label=$1
	storage_projection=$(guest_run 'doas /usr/local/libexec/ajo/app-boundary floor deploy >/dev/null && doas cat /var/lib/ajo-state/storage/last.tsv')
	printf '%s\n' "$storage_projection" | awk -F '\t' '
		$1 == "schema" && $2 == "ajo.storage.state/v1" { schema++ }
		$1 == "context" && $2 == "deploy" { context++ }
		$1 == "result" && $2 == "ready" { ready++ }
		$1 == "required_free_kib" && $2 == "1572864" { required_blocks++ }
		$1 == "required_free_inodes" && $2 == "74576" { required_inodes++ }
		$1 == "host_floor_kib" && $2 == "524288" { blocks++ }
		$1 == "host_floor_inodes" && $2 == "8192" { inodes++ }
		END { exit schema == 1 && context == 1 && ready == 1 &&
			required_blocks == 1 && required_inodes == 1 &&
			blocks == 1 && inodes == 1 ? 0 : 1 }
	' || die "$storage_label did not enforce and publish the host storage floor"
}

assert_project_quota() {
	quota_label=$1
	# Remote shell body: expansions belong to the guest.
	# shellcheck disable=SC2016
	quota_state=$(guest_run '
		set -eu
		root_source=
		root_options=
		root_rows=0
		while read -r source mountpoint filesystem options remainder; do
			if [ "$mountpoint" = / ]; then
				root_source=$source
				root_options=$options
				root_rows=$((root_rows + 1))
			fi
		done < /proc/mounts
		[ "$root_rows" -eq 1 ] && [ -n "$root_source" ] && [ -n "$root_options" ]
		doas /usr/sbin/dumpe2fs -h "$root_source"
		printf "root_options\t%s\n" "$root_options"
		backup_attributes=$(doas /bin/lsattr -pd /var/lib/ajo-backups)
		printf "backup_attributes\t%s\n" "$backup_attributes"
		doas /usr/sbin/repquota -P -n -O csv /
	')
	printf '%s\n' "$quota_state" | awk -F ':' '
		$1 == "Filesystem features" {
			for (field = 2; field <= NF; field++) {
				count = split($field, values, /[[:space:]]+/)
				for (feature = 1; feature <= count; feature++) {
					if (values[feature] == "quota") quota++
					if (values[feature] == "project") project++
				}
			}
			rows++
		}
		END { exit rows == 1 && quota == 1 && project == 1 ? 0 : 1 }
	' || die "$quota_label root filesystem lacks project quota features"
	printf '%s\n' "$quota_state" | awk -F '\t' '
		$1 == "root_options" {
			count = split($2, options, ",")
			for (option = 1; option <= count; option++)
				if (options[option] == "prjquota") mounted++
			rows++
		}
		END { exit rows == 1 && mounted == 1 ? 0 : 1 }
	' || die "$quota_label root filesystem is not mounted with project quotas"
	printf '%s\n' "$quota_state" | awk -F '\t' '
		$1 == "backup_attributes" {
			value = $2
			sub(/^[[:space:]]+/, "", value)
			count = split(value, attributes, /[[:space:]]+/)
			if (attributes[1] == "200000" && attributes[2] ~ /P/)
				valid++
			rows++
		}
		END { exit rows == 1 && valid == 1 ? 0 : 1 }
	' || die "$quota_label backup tree lacks its project identity or inheritance"
	printf '%s\n' "$quota_state" | awk -F ',' '
		$1 == "Project" && $6 == "BlockHardLimit" &&
			$10 == "FileHardLimit" { header++ }
		NF == 11 {
			project = $1
			sub(/^#/, "", project)
			if (project == "200000" && $5 == 0 && $6 == "2097152" &&
			    $9 == 0 && $10 == "8192")
				valid++
			if (project == "200000") rows++
		}
		END { exit header == 1 && rows == 1 && valid == 1 ? 0 : 1 }
	' || die "$quota_label backup project quota is not applied and readable"
}

# Tenant Apps share MemTotal minus the host reserve on /ajo; the admin runs
# outside that subtree, in its own /ajo-admin parent, and its engine inherits
# the low OOM score root gave its launcher.
assert_memory_ceiling() {
	ceiling_label=$1
	# Remote shell body: expansions belong to the guest.
	# shellcheck disable=SC2016
	ceiling_state=$(guest_run '
		set -eu
		. /etc/ajo-resource-limits.conf
		total=$(awk "\$1 == \"MemTotal:\" { print \$2 }" /proc/meminfo)
		printf "expected\t%s\n" "$((total * 1024 - AJO_HOST_MEMORY_RESERVE))"
		printf "ceiling\t%s\n" "$(cat /sys/fs/cgroup/ajo/memory.max)"
		admin_pid=$(podman inspect --format "{{.State.Pid}}" admin)
		printf "admin\t%s\n" "$(cat "/proc/$admin_pid/cgroup")"
		printf "oom\t%s\n" "$(cat "/proc/$admin_pid/oom_score_adj")"
		printf "oom_expected\t%s\n" "$AJO_ADMIN_OOM_SCORE_ADJ"
	')
	ceiling_expected=$(printf '%s\n' "$ceiling_state" | awk -F '\t' '$1 == "expected" { print $2 }')
	ceiling_value=$(printf '%s\n' "$ceiling_state" | awk -F '\t' '$1 == "ceiling" { print $2 }')
	case $ceiling_expected in '' | *[!0-9]* | 0) die "$ceiling_label has no memory past its reserve" ;; esac
	[ "$ceiling_value" = "$ceiling_expected" ] ||
		die "$ceiling_label caps tenants at $ceiling_value, not $ceiling_expected"
	printf '%s\n' "$ceiling_state" | grep -Eqx 'admin	0::/ajo-admin/libpod-[0-9a-f]{64}' ||
		die "$ceiling_label runs the admin inside the tenant subtree"
	ceiling_oom=$(printf '%s\n' "$ceiling_state" | awk -F '\t' '$1 == "oom" { print $2 }')
	ceiling_oom_expected=$(printf '%s\n' "$ceiling_state" | awk -F '\t' '$1 == "oom_expected" { print $2 }')
	case $ceiling_oom_expected in -[1-9]*) ;; *) die "$ceiling_label has no admin OOM score configured" ;; esac
	[ "$ceiling_oom" = "$ceiling_oom_expected" ] ||
		die "$ceiling_label runs the admin engine at OOM score $ceiling_oom, not $ceiling_oom_expected"
}

# The sweep finds the admin's pasta, the process in its launcher cgroup that
# holds the container's network namespace open, and passes with it. Killed,
# as an OOM at the tenant ceiling kills a bystander's, the admin keeps running
# unreachable until the next sweep restarts it, publishes the cause and logs
# it; the sweep after that is clean. crond stays stopped, and a sweep it
# already started is waited for, so no minute job races these runs.
assert_helper_restart() {
	helper_label=$1
	guest_run 'doas rc-service crond stop' >/dev/null
	# Remote shell body: expansions belong to the guest.
	# shellcheck disable=SC2016
	helper_state=$(guest_run '
		wait=0
		# By process name: the command line of this shell names the sweep too.
		while pgrep -x contain-apps >/dev/null && [ "$wait" -lt 120 ]; do
			sleep 1
			wait=$((wait + 1))
		done
		pasta() {
			for pid in $(doas cat /sys/fs/cgroup/ajo-admin/.launcher/cgroup.procs); do
				case $(cat "/proc/$pid/comm" 2>/dev/null) in pasta* | passt*) printf "%s\n" "$pid" ;; esac
			done
		}
		contain() {
			doas /usr/local/libexec/ajo/contain-apps >/dev/null 2>&1
			printf "%s\t%s\n" "$1" "$(doas cut -f 2 /var/lib/ajo-state/contain/last.tsv | tail -n 3 | tr "\n" " ")"
		}
		contain before
		before=$(pasta)
		printf "pasta\t%s\n" "$before"
		[ -n "$before" ] && kill -KILL $before
		sleep 1
		printf "killed\t%s\n" "$(pasta)"
		contain lost
		after=$(pasta)
		printf "after\t%s\n" "$after"
		contain after
		doas grep -c "contain-apps: \[ajo\] contain-apps: restarted admin, which lost its network helper" /var/log/messages
	')
	guest_run 'doas rc-service crond start' >/dev/null
	printf '%s\n' "$helper_state" | grep -Eqx 'before	ok  1 ' ||
		die "$helper_label did not pass the sweep with the admin's pasta: $helper_state"
	printf '%s\n' "$helper_state" | grep -Eqx 'pasta	[1-9][0-9]*' ||
		die "$helper_label runs the admin without one pasta in its launcher cgroup: $helper_state"
	printf '%s\n' "$helper_state" | grep -Eqx 'killed	' ||
		die "$helper_label kept a pasta for the admin after it was killed: $helper_state"
	printf '%s\n' "$helper_state" | grep -Eqx 'lost	failed network_helper_lost 1 ' ||
		die "$helper_label did not publish the admin's lost network helper: $helper_state"
	printf '%s\n' "$helper_state" | grep -Eqx 'after	ok  1 ' ||
		die "$helper_label did not pass the sweep after restarting the admin: $helper_state"
	printf '%s\n' "$helper_state" | tail -n 1 | grep -Eqx '[1-9][0-9]*' ||
		die "$helper_label did not log the admin's restart: $helper_state"
	assert_admin_answers "$helper_label"
}

# A tenant engine that exits is relaunched by its restart policy from under
# conmon. conmon hands the relaunch the score it started with, the launch's,
# but the floor it inherits is conmon's: the lowest score a process may set
# itself. So a verified tenant's conmon runs at the App's score and only its
# pasta lower, and the relaunched engine, before any sweep rescores it, cannot
# rank itself below another App's. The probe is a tenant copy of the shipped
# admin image with its own APP_SECRET, launched as a deployment launches and
# removed afterwards under the deployment lock; its port claim stays, as every
# App's does. It is killed only once it answers, past its first migration.
# crond stays stopped, and a sweep it already started is waited for.
assert_restart_score() {
	restart_label=$1
	guest_run 'doas rc-service crond stop' >/dev/null
	# Remote shell body: expansions belong to the guest.
	# shellcheck disable=SC2016
	restart_state=$(guest_run '
		set -eu
		. /etc/ajo-resource-limits.conf
		printf "expected\t%s\t%s\n" "$AJO_APP_OOM_SCORE_ADJ" "$AJO_HELPER_OOM_SCORE_ADJ"
		wait=0
		while pgrep -x contain-apps >/dev/null && [ "$wait" -lt 120 ]; do
			sleep 1
			wait=$((wait + 1))
		done
		lib=/usr/local/libexec/ajo
		data=/var/lib/ajo-data/probe
		logs=/var/lib/ajo-logs/probe
		env=/var/lib/ajo-env/probe.env
		exec 9> /var/lib/ajo-ops/deploy/lock
		flock 9
		trap "podman rm -f probe >/dev/null 9>&-; podman unshare rm -rf -- $data $logs 9>&-; rm -f -- $env" EXIT
		image=$(podman inspect --format "{{.Image}}" admin 9>&-)
		port=$("$lib/port" claim probe 9>&-)
		(umask 077; printf "APP_SECRET=%s\n" "$(od -An -N32 -tx1 /dev/urandom | tr -d " \n")" > "$env")
		mkdir -m 0750 "$data"
		podman unshare chown 1000 "$data" 9>&-
		mkdir "$logs"
		podman unshare sh -c "chgrp 1000 $logs && chmod 2755 $logs" 9>&-
		"$lib/app-launch" probe "$image" >/dev/null 9>&-
		answers() {
			wait=0
			until timeout 6 wget -q -O /dev/null -T 5 --header "Host: probe.$(cat /etc/hostname)" "http://127.0.0.1:$port/" 9>&-; do
				[ "$wait" -lt 30 ] || return 1
				sleep 2
				wait=$((wait + 1))
			done
		}
		# <label> <engine PID> and the scores of the engine, conmon and pasta.
		state() {
			pids=$(podman inspect --format "{{.State.Pid}} {{.State.ConmonPid}}" probe 9>&-)
			engine=${pids% *}
			pasta=
			for pid in $(doas cat /sys/fs/cgroup/ajo/probe/.launcher/cgroup.procs); do
				case $(cat "/proc/$pid/comm" 2>/dev/null) in
					pasta* | passt*) pasta="$pasta$(cat "/proc/$pid/oom_score_adj") " ;;
				esac
			done
			printf "%s\t%s\t%s\t%s\t%s\n" "$1" "$engine" "$(cat "/proc/$engine/oom_score_adj")" \
				"$(cat "/proc/${pids#* }/oom_score_adj")" "$pasta"
		}
		answers
		state verified
		killed=$engine
		doas kill -KILL "$killed"
		wait=0
		while [ "$wait" -lt 60 ]; do
			sleep 1
			wait=$((wait + 1))
			case $(podman inspect --format "{{.State.Pid}}" probe 9>&- || :) in
				"$killed" | 0 | "") ;;
				*) break ;;
			esac
		done
		answers
		state restarted
		# As the operator in its user namespace, without the kernel capability
		# a lower score needs: only the floor decides.
		if podman unshare sh -c "printf %s $((AJO_APP_OOM_SCORE_ADJ - 1)) > /proc/$engine/oom_score_adj" 2>/dev/null 9>&-; then
			printf "floor\tlowered\n"
		else
			printf "floor\trefused\n"
		fi
		swept=0
		doas "$lib/app-boundary" verify probe 9>&- || swept=$?
		printf "sweep\t%s\n" "$swept"
		state swept
	') || die "$restart_label could not run the tenant probe: $restart_state"
	guest_run 'doas rc-service crond start' >/dev/null
	restart_app=$(printf '%s\n' "$restart_state" | awk -F '\t' '$1 == "expected" { print $2 }')
	restart_helper=$(printf '%s\n' "$restart_state" | awk -F '\t' '$1 == "expected" { print $3 }')
	case $restart_app:$restart_helper in
		*[!0-9:-]* | :* | *:) die "$restart_label did not read the OOM scores it expects: $restart_state" ;;
	esac
	restart_verified=$(printf '%s\n' "$restart_state" | awk -F '\t' '$1 == "verified" { print $2 }')
	case $restart_verified in
		'' | *[!0-9]*) die "$restart_label did not launch the tenant probe: $restart_state" ;;
	esac
	restart_engine=$(printf '%s\n' "$restart_state" | awk -F '\t' '$1 == "restarted" { print $2 }')
	case $restart_engine in
		'' | *[!0-9]* | "$restart_verified") die "$restart_label saw no automatic restart of the killed engine: $restart_state" ;;
	esac
	printf '%s\n' "$restart_state" | grep -Fqx 'floor	refused' ||
		die "$restart_label let a relaunched tenant engine rank itself below the App's OOM score: $restart_state"
	restart_scores="$restart_app	$restart_app	$restart_helper "
	printf '%s\n' "$restart_state" | grep -Fqx "verified	$restart_verified	$restart_scores" ||
		die "$restart_label did not score a verified tenant's engine, conmon and pasta as expected: $restart_state"
	printf '%s\n' "$restart_state" | grep -Fqx 'sweep	0' ||
		die "$restart_label did not verify the restarted tenant: $restart_state"
	printf '%s\n' "$restart_state" | grep -Fqx "swept	$restart_engine	$restart_scores" ||
		die "$restart_label did not rescore the restarted tenant as expected: $restart_state"
}

# app-restore on the guest's BusyBox. The listing refuses a hard link followed
# by a member of its name. A hard link that reaches a sibling leaf through a
# climbing symlink must leave the sibling's bytes and link count alone: to a
# file of the restoring account the extraction makes it and the link check
# refuses it; to a file of an App's user the kernel refuses it, unless that
# file is world-writable, when the owner check refuses it. Directories the
# archive makes read-only restore, and the leaf goes to the App's user.
assert_restore_confined() {
	confine_label=$1
	confine_fixtures=
	for confine_fixture in link-escape link-chain read-only; do
		confine_encoded=$(base64 -w 0 < "$smoke_dir/app-restore/$confine_fixture.tar.gz") ||
			die "$confine_label cannot encode the restore fixture $confine_fixture"
		confine_fixtures="$confine_fixtures $confine_fixture:$confine_encoded"
	done
	# Remote shell body: expansions belong to the guest.
	# shellcheck disable=SC2016
	confine_result=$(guest_run '
		set -eu
		data=/var/lib/ajo-data
		restore=/usr/local/libexec/ajo/app-restore
		{ [ ! -e "$data/demo" ] && [ ! -e "$data/other" ]; } || exit 1
		work=$(mktemp -d)
		trap "rm -rf -- \"$work\"; podman unshare rm -rf -- \"$data/other\" \"$data/demo\"" EXIT
		for fixture in '"$confine_fixtures"'; do
			printf "%s" "${fixture#*:}" | base64 -d > "$work/${fixture%%:*}.tar.gz"
			sha256sum "$work/${fixture%%:*}.tar.gz" > "$work/${fixture%%:*}.tar.gz.sha256"
		done
		mkdir -m 0755 "$data/other"
		printf "sibling\n" > "$data/other/x"
		chmod 0644 "$data/other/x"
		confined() {
			if "$restore" demo "$work/$1.tar.gz" 2> "$work/err"; then
				exit 1
			fi
			grep -Fqx "app-restore: $2" "$work/err" || exit 1
			[ "$(cat "$data/other/x")" = sibling ] || exit 1
			[ "$(stat -c %h "$data/other/x")" = 1 ] || exit 1
			[ -z "$(ls -A "$data" | grep -E "^[.]?demo([.]|$)")" ] || exit 1
		}
		confined link-escape "the archive lists a member twice"
		confined link-chain "the archive links outside the App leaf"
		podman unshare chown -R 1000:1000 "$data/other"
		confined link-chain "the archive did not extract"
		podman unshare chmod 0666 "$data/other/x"
		confined link-chain "the archive links to a file of another account"
		"$restore" demo "$work/read-only.tar.gz" > /dev/null
		[ "$(podman unshare stat -c "%u:%g %a" "$data/demo" "$data/demo/cache" "$data/demo/sealed")" = "1000:0 755
1000:1000 555
1000:1000 0" ] || exit 1
		[ "$(podman unshare cat "$data/demo/sealed/entry")" = sealed ] || exit 1
		printf AJO-RESTORE-CONFINED
	')
	case $confine_result in
		*AJO-RESTORE-CONFINED*) ;;
		*) die "$confine_label restore was not confined to the App leaf: $confine_result" ;;
	esac
}

# Root stays shut and the server offers only key authentication; the denial line
# carries the method list the server advertised.
assert_ssh_offers_keys_only() {
	refusal_label=$1
	root_attempt=$(guest_ssh -i "$owner_key" root@127.0.0.1 'printf AJO-ROOT')
	case $root_attempt in
		*AJO-ROOT*) die "$refusal_label let root in over SSH" ;;
	esac

	method_attempt=$(guest_ssh -o PubkeyAuthentication=no -o IdentitiesOnly=yes \
		ajo-ops@127.0.0.1 'printf AJO-NOKEY')
	case $method_attempt in
		*AJO-NOKEY*) die "$refusal_label authenticated without a key" ;;
		*'(publickey)'*) ;;
		*) die "$refusal_label offers more than public keys: $method_attempt" ;;
	esac
}

assert_ingress_refuses() {
	refuse_label=$1
	refuse_host=$2
	ingress_request "$refuse_host" "$session_dir/ingress-refuse"
	if [ "$ingress_status" -eq 0 ]; then
		die "$refuse_label served a request for Host $refuse_host"
	fi
	# A status line means nginx chose a server block and answered. The refusal
	# must not answer at all.
	if grep -Eq 'HTTP/1\.[01] [0-9]{3}' "$session_dir/ingress-refuse"; then
		die "$refuse_label answered Host $refuse_host with a status line"
	fi
}

# The admin the image ships answers on the host name once a boot reaches the
# login prompt: local.d installed it, or resumed it, before getty started.
assert_admin_answers() {
	answer_label=$1
	ingress_request "$metadata_hostname" "$session_dir/ingress-answer"
	if ! grep -Eq 'HTTP/1\.[01] [23][0-9][0-9]' "$session_dir/ingress-answer"; then
		die "$answer_label did not answer Host $metadata_hostname with the admin"
	fi
}

assert_ready_result() {
	result_label=$1
	result_value=$2
	result_log=$3
	if [ -z "$result_value" ]; then
		die "$result_label reported an empty first-boot result"
	fi
	case $result_value in
		ready) ;;
		degraded)
			degraded_reason=$(
				awk '
					{
						line = $0
						sub(/\r$/, "", line)
						prefix = "[ajo] [error] first boot degraded: "
						position = index(line, prefix)
						if (position) {
							reason = substr(
								line,
								position + length(prefix)
							)
							found = 1
						}
					}
					END {
						if (found)
							print reason
					}
				' "$result_log"
			)
			if [ -z "$degraded_reason" ]; then
				degraded_reason='reason missing from serial log'
			fi
			die "$result_label reported result=degraded: $degraded_reason"
			;;
		*) die "$result_label reported unexpected result=$result_value" ;;
	esac
}

assert_degraded_result() {
	result_label=$1
	result_value=$2
	result_log=$3
	expected_degraded_reason=$4
	if [ "$result_value" != degraded ]; then
		die "$result_label reported result=$result_value instead of degraded"
	fi
	if ! degraded_reason=$(
		awk '
			{
				line = $0
				sub(/\r$/, "", line)
				prefix = "[ajo] [error] first boot degraded: "
				position = index(line, prefix)
				if (!position)
					next
				seen++
				reason = substr(line, position + length(prefix))
			}
			END {
				if (seen != 1)
					exit 1
				print reason
			}
		' "$result_log"
	); then
		die "$result_label did not print exactly one degraded reason"
	fi
	if [ "$degraded_reason" != "$expected_degraded_reason" ]; then
		die "$result_label reported unexpected degraded reason=$degraded_reason"
	fi
}

boot_clone() {
	boot_label=$1
	boot_image=$2
	boot_serial_log=$3
	boot_qemu_log=$4
	failure_clone=$boot_label
	serial_log=$boot_serial_log
	boot_duration_ms=
	# Every clone is a different host with a different key -- the suite asserts
	# exactly that -- so a known-hosts file carried across boots turns the second
	# clone into a changed-key warning prepended to the output of EVERY command,
	# not just the first. Anything reading by position then reads the banner.
	rm -f -- "$session_dir/guest-known-hosts"
	case $boot_serial_log in
		"$session_dir"/*) ;;
		*) die "refusing an audit path outside the owned session for $boot_label" ;;
	esac
	AJO_IMDS_AUDIT=$boot_serial_log.metadata-requests
	export AJO_IMDS_AUDIT
	: > "$serial_log" ||
		die "cannot initialize $boot_label serial log"
	: > "$boot_qemu_log" ||
		die "cannot initialize $boot_label QEMU log"
	: > "$AJO_IMDS_AUDIT" ||
		die "cannot initialize $boot_label metadata request audit"

	boot_started=$(monotonic_ms) ||
		die "cannot read $boot_label boot start clock"
	qemu-system-x86_64 \
		-machine q35,accel=kvm \
		-cpu host \
		-m 512 \
		-smp 1 \
		-drive "file=$boot_image,format=qcow2,if=virtio" \
		-netdev "user,id=n0,net=169.254.0.0/16,host=169.254.0.2,dhcpstart=169.254.0.20,guestfwd=tcp:169.254.169.254:80-cmd:php $metadata_responder,hostfwd=tcp:127.0.0.1:$ingress_port-169.254.0.20:80,hostfwd=tcp:127.0.0.1:$command_port-169.254.0.20:22,hostfwd=tcp:127.0.0.1:$tls_port-169.254.0.20:443" \
		-device virtio-net-pci,netdev=n0 \
		-nographic \
		-serial "file:$serial_log" \
		-monitor none \
		< /dev/null > "$boot_qemu_log" 2>&1 &
	qemu_pid=$!
	qemu_running=true
	if ! qemu_identity=$(path_identity "/proc/$qemu_pid"); then
		if ! kill "$qemu_pid" 2>/dev/null; then
			error "$boot_label QEMU exited before its process identity could be recorded"
		fi
		reap_qemu
		die "$boot_label QEMU failed to start (status $qemu_wait_status)"
	fi
	boot_deadline=$((boot_started + boot_timeout_ms))

	while :; do
		if ! qemu_is_owned || qemu_is_zombie; then
			reap_qemu
			die "$boot_label QEMU exited before the smoke timeout (status $qemu_wait_status)"
		fi
		boot_now=$(monotonic_ms) ||
			die "cannot read $boot_label boot clock"
		if [ -n "$boot_stop_marker" ] &&
			grep -Fq -- "$boot_stop_marker" "$serial_log"
		then
			break
		fi
		if [ -z "$boot_duration_ms" ] &&
			grep -Fq -- 'ajo-server login:' "$serial_log"
		then
			boot_duration_ms=$((boot_now - boot_started))
			sleep "$boot_settle_seconds"
			if ! qemu_is_owned || qemu_is_zombie; then
				reap_qemu
				die "$boot_label QEMU exited during the terminal-marker settling window (status $qemu_wait_status)"
			fi
			break
		fi
		[ "$boot_now" -lt "$boot_deadline" ] || break
		sleep 1
	done

	# The only assertions that need the guest alive. Everything else reads the
	# serial log after the fact, so this hook exists rather than a second boot:
	# a boot that installs the admin costs about twenty seconds, and there are
	# already ten boots.
	if [ -n "${boot_live_hook:-}" ]; then
		"$boot_live_hook" "$boot_label"
	fi

	stop_qemu ||
		die "cannot stop $boot_label owned QEMU at the smoke timeout"
	if ! awk '{ print }' "$AJO_IMDS_AUDIT" >> "$metadata_requests_union"; then
		die "cannot accumulate $boot_label metadata request audit"
	fi
}

# A clone is a copy-on-write overlay of the decompressed release image, so
# every clone starts from the same raw disk bytes.
clone_image() {
	if ! qemu-img create -q -f qcow2 -F raw -b "$pristine_image" "$1"; then
		die "cannot create $2 from the decompressed release image"
	fi
}

# The host records the release it was built as, where the operator reads it
# over SSH, and that record matches the release directory and its manifest.
assert_release_recorded() {
	release_record=$(guest_run 'cat /usr/local/share/ajo/release.tsv')
	for release_line in "release$tab$release_tag" \
		"host_contract$tab$release_host_contract"
	do
		printf '%s\n' "$release_record" | grep -Fqx -- "$release_line" ||
			die "$1 does not record its release: $release_line"
	done
}

# Runs while the guest is still up. Named rather than inlined so a fault boot can
# leave it unset: a degraded host never starts nginx, and asserting HTTP against
# one would hang for the full timeout and then blame the wrong thing.
assert_ingress_contract() {
	ingress_label=$1
	assert_ingress_refuses "$ingress_label" 'unknown.example'
	assert_ingress_refuses "$ingress_label" "127.0.0.1:$ingress_port"
	assert_admin_answers "$ingress_label"

	assert_owner_can_log_in "$ingress_label"
	assert_release_recorded "$ingress_label"
	assert_storage_floor "$ingress_label"
	assert_project_quota "$ingress_label"
	assert_memory_ceiling "$ingress_label"
	assert_helper_restart "$ingress_label"
	assert_memory_ceiling "$ingress_label"
	assert_restart_score "$ingress_label"
	assert_restore_confined "$ingress_label"
	assert_ssh_offers_keys_only "$ingress_label"
	assert_ops_agent_answers "$ingress_label"
	assert_acme_authority "$ingress_label" letsencrypt \
		https://acme-v02.api.letsencrypt.org/directory
	assert_renewal_is_scheduled "$ingress_label"
	assert_renewal_fails_closed "$ingress_label"
	assert_renewal_success_branch "$ingress_label"
	assert_preview_guard "$ingress_label"
	plant_tls_material "$ingress_label"
}

# A snapshot-derived Droplet arrives with the whole filesystem of the host it was
# cloned from, and 20-tls.conf is the one file first boot never rewrote: it named
# the previous host and pointed at that host's certificate and private key, both
# of which came across too. This plants exactly that state so the next boot has
# something to be judged on.
#
# Two sites, not one. Deleting a certificate that belongs to this host every boot
# would be the worse bug -- the host would serve plain HTTP until a new issuance and
# nobody would connect it to a reboot -- so the case that must SURVIVE is planted
# alongside the case that must go.
plant_tls_material() {
	plant_label=$1
	guest_run 'doas mkdir -p /etc/ssl/ajo' >/dev/null
	for plant_name in other.example "$metadata_hostname" "demo.$metadata_hostname"; do
		guest_run "doas sh -c 'printf %s\\\\n planted > /etc/ssl/ajo/$plant_name.pem'" >/dev/null
		guest_run "doas sh -c 'printf %s\\\\n planted > /etc/ssl/ajo/$plant_name.key'" >/dev/null
	done
	guest_run "doas sh -c 'printf \"server {\\n\\tserver_name other.example;\\n}\\n\" > /etc/nginx/http.d/20-tls.conf'" >/dev/null
	# The harness stops QEMU rather than shutting the guest down, so anything
	# still in the guest's page cache never reaches the image and the next boot
	# would be judged on files that were never there.
	guest_run 'doas sync' >/dev/null

	case $(guest_run 'doas ls /etc/ssl/ajo/ | tr "\n" " "') in
		*other.example.key*) ;;
		*) die "$plant_label could not plant TLS material for another host" ;;
	esac
	case $(guest_run 'test -f /etc/nginx/http.d/20-tls.conf && printf PLANTED') in
		*PLANTED*) ;;
		*) die "$plant_label could not plant a TLS site for another host" ;;
	esac
}

# And the judgement, one boot later. The site naming another host is gone with
# its key, and this host's own material is untouched.
assert_foreign_tls_discarded() {
	discard_label=$1
	assert_owner_can_log_in "$discard_label"
	assert_storage_floor "$discard_label"
	case $(guest_run 'test -e /etc/nginx/http.d/20-tls.conf && printf STILL-THERE') in
		*STILL-THERE*) die "$discard_label kept a TLS site issued to another host" ;;
	esac
	remaining=$(guest_run 'doas ls /etc/ssl/ajo/ | tr "\n" " "')
	case $remaining in
		*other.example*) die "$discard_label kept TLS material for another host: $remaining" ;;
	esac
	case $remaining in
		*"$metadata_hostname.pem"*) ;;
		*) die "$discard_label discarded its own certificate: $remaining" ;;
	esac
	case $remaining in
		*"$metadata_hostname.key"*) ;;
		*) die "$discard_label discarded its own private key: $remaining" ;;
	esac
	# Material named strictly under this host belongs to a tenant and survives.
	case $remaining in
		*"demo.$metadata_hostname.pem"*) ;;
		*) die "$discard_label discarded a tenant certificate: $remaining" ;;
	esac
	case $remaining in
		*"demo.$metadata_hostname.key"*) ;;
		*) die "$discard_label discarded a tenant private key: $remaining" ;;
	esac
	assert_admin_answers "$discard_label"
}

# Renewal costs no crontab edit because alpine-baselayout already run-parts
# /etc/periodic/15min; the host's first certificate adds one minute line. That
# is only true while crond is running and the hooks are executable, and both are
# easy to lose silently.
assert_renewal_is_scheduled() {
	schedule_label=$1
	case $(guest_run 'doas rc-service crond status 2>&1') in
		*started*) ;;
		*) die "$schedule_label is not running crond, so nothing renews" ;;
	esac
	case $(guest_run 'test -x /etc/periodic/15min/ajo-renew-cert && test -x /usr/local/libexec/ajo/first-cert && printf HOOK-OK') in
		*HOOK-OK*) ;;
		*) die "$schedule_label has no executable renewal hooks" ;;
	esac
	case $(guest_run 'doas grep -q "run-parts /etc/periodic/15min" /etc/crontabs/root && doas grep -Fqx "* * * * * /usr/local/libexec/ajo/first-cert" /etc/crontabs/root && printf CRON-OK') in
		*CRON-OK*) ;;
		*) die "$schedule_label has no crontab running the renewal hooks" ;;
	esac
}

# The host name reaches this guest's own nginx only through an /etc/hosts line
# the harness adds, so renew-cert's self-probe passes exactly while an
# assertion wants a request made. crond stays stopped meanwhile: the minute job
# must neither race these runs nor reach a real authority.
reach_own_name() {
	guest_run 'doas rc-service crond stop' >/dev/null
	guest_run "doas sh -c 'printf \"127.0.0.1 %s\\n\" $metadata_hostname >> /etc/hosts'" >/dev/null
	case $(guest_run "grep -c ' $metadata_hostname\$' /etc/hosts") in
		1) ;;
		*) die 'the harness could not make the host name reach its own nginx' ;;
	esac
}

forget_own_name() {
	guest_run "doas sed -i '/^127.0.0.1 $metadata_hostname\$/d' /etc/hosts" >/dev/null
	guest_run 'doas rm -f /var/lib/ajo-domains/retry.tsv' >/dev/null
	guest_run 'doas rc-service crond start' >/dev/null
	case $(guest_run "grep -c ' $metadata_hostname\$' /etc/hosts; doas rc-service crond status 2>&1") in
		0*started*) ;;
		*) die 'the harness could not undo the name it made reachable' ;;
	esac
}

# The ops agent had been checked only as source text; a maintained boot is
# where it runs. A refused request is the perfect probe: it exercises every
# stage of the channel -- the FIFO the agent created, the supervised service,
# the validation, the refusal by name, the per-request receipt -- without
# touching the admin. The verbs themselves belong to a boot with a tenant App
# to verb, which this suite does not have.
assert_ops_agent_answers() {
	ops_label=$1
	case $(guest_run 'doas rc-service ajo-ops-agent status 2>&1') in
		*started*) ;;
		*) die "$ops_label is not running the ops agent" ;;
	esac
	# As ajo-ops, no doas anywhere below: the operator owns the directory,
	# and the agent must be answering as the operator too.
	case $(guest_run 'test -p /var/lib/ajo-ops/requests && printf FIFO-OK') in
		*FIFO-OK*) ;;
		*) die "$ops_label agent created no request FIFO" ;;
	esac

	guest_run 'printf "ajo.ops.request/v1\tsmoke-ops-1\tstart\tghost\n" > /var/lib/ajo-ops/requests' >/dev/null ||
		die "$ops_label operator could not write the request FIFO"
	ops_result=
	ops_attempt=1
	while [ "$ops_attempt" -le 20 ]; do
		ops_result=$(guest_run 'cat /var/lib/ajo-ops/results/ops.smoke-ops-1.json 2>/dev/null || true')
		[ -z "$ops_result" ] || break
		ops_attempt=$((ops_attempt + 1))
		sleep 1
	done
	case $ops_result in
		*'"schema":"ajo.receipt/v1","id":"smoke-ops-1","kind":"ops"'*'"state":"refused","detail":"container_unknown"'*) ;;
		*) die "$ops_label agent did not refuse an unknown container by name: $ops_result" ;;
	esac

	# A verb outside the closed set is refused as such, in a receipt of its
	# own that leaves the first one in place.
	guest_run 'printf "ajo.ops.request/v1\tsmoke-ops-2\trm\tghost\n" > /var/lib/ajo-ops/requests' >/dev/null ||
		die "$ops_label operator could not write the second request"
	ops_attempt=1
	while [ "$ops_attempt" -le 20 ]; do
		ops_result=$(guest_run 'cat /var/lib/ajo-ops/results/ops.smoke-ops-2.json 2>/dev/null || true')
		[ -z "$ops_result" ] || break
		ops_attempt=$((ops_attempt + 1))
		sleep 1
	done
	case $ops_result in
		*'"state":"refused","detail":"verb_unknown"'*) ;;
		*) die "$ops_label agent did not refuse a verb outside the set: $ops_result" ;;
	esac
	case $(guest_run 'cat /var/lib/ajo-ops/results/ops.smoke-ops-1.json 2>/dev/null || true') in
		*'"id":"smoke-ops-1"'*) ;;
		*) die "$ops_label second receipt replaced the first" ;;
	esac
}

# The renewal wrapper had been checked only as source text. Running it is the
# point: a wrapper that reloads nginx after a failed renewal replaces a working
# certificate with nothing, and no amount of reading proves it does not.
#
# The failure has to be arranged rather than assumed. There is no certificate
# authority here, but the guest can reach the real one through QEMU's user-mode
# network, and a suite that quietly ordered certificates for a name it does not
# own would be worse than no suite. So the configuration is pointed at an address
# that cannot answer, and put back afterwards.
assert_renewal_fails_closed() {
	renewal_label=$1
	before=$(guest_run 'doas ls /etc/nginx/http.d/ | tr "\n" " "')
	guest_run 'doas cp /etc/acme-client.conf /etc/acme-client.conf.smoke' >/dev/null
	guest_run 'doas sed -i "s|api url .*|api url \"https://127.0.0.1:1/directory\"|" /etc/acme-client.conf' >/dev/null
	# If that edit ever stops matching, this suite quietly starts ordering
	# certificates from a real authority for a name it does not own. Confirm the
	# arrangement took before running anything that would reach the network.
	case $(guest_run 'doas grep -c "127.0.0.1:1/directory" /etc/acme-client.conf') in
		1) ;;
		*) die "$renewal_label could not point the renewal at an unreachable authority" ;;
	esac
	reach_own_name

	# The status alone would be a false pass waiting to happen: a missing file, a
	# refused doas, and a wrapper that failed correctly all exit 1. What
	# distinguishes them is that only the third says so.
	case $(guest_run 'doas /usr/local/libexec/ajo/renew-cert 2>&1 >/dev/null; printf "|exit=%s" "$?"') in
		*'renew-cert: acme-client failed'*'renew-cert: nginx was NOT reloaded'*'|exit=1')
			;;
		*) die "$renewal_label renewal did not fail closed against an unreachable authority" ;;
	esac

	after=$(guest_run 'doas ls /etc/nginx/http.d/ | tr "\n" " "')
	[ "$before" = "$after" ] ||
		die "$renewal_label failed renewal changed the served sites"
	case $(guest_run 'doas nginx -t 2>&1 | tail -1') in
		*successful*) ;;
		*) die "$renewal_label failed renewal left nginx invalid" ;;
	esac

	# And the scheduled path is the same path. Running run-parts here rather than
	# on a healthy configuration is deliberate: it is the only way to watch the
	# timer reach the wrapper without ordering a certificate to prove it. The
	# failure above started the name's backoff, which the periodic run honours,
	# so the record goes first. The hook writes to syslog.
	case $(guest_run 'doas sh -c "rm -f /var/lib/ajo-domains/retry.tsv && run-parts /etc/periodic/15min"; doas grep -F "renew-cert: acme-client failed" /var/log/messages') in
		*'renew-cert: [ajo] [error] renew-cert: acme-client failed'*) ;;
		*) die "$renewal_label periodic run did not reach the renewal wrapper and syslog" ;;
	esac
	case $(guest_run 'doas cat /var/lib/ajo-domains/retry.tsv') in
		"$metadata_hostname	1	"*) ;;
		*) die "$renewal_label periodic failure started no backoff" ;;
	esac

	forget_own_name
	guest_run 'doas mv -f /etc/acme-client.conf.smoke /etc/acme-client.conf' >/dev/null
	assert_admin_answers "$renewal_label after a failed renewal"
}

# The certificate the stand-in below installs, minted on the host because nothing
# in the guest can mint one. The image closure carries libcrypto3 and libssl3 for
# nginx and acme-client to link against and no `openssl` command to drive them;
# ssh-keygen makes keys and not X.509 certificates; and the one program in the
# image that can produce a certificate is the one that would have to ask a real
# authority for it.
#
# One day of validity, and an organisation no authority would ever put its name
# to. Test material has to be unmistakable wherever it turns up.
mint_tls_material() {
	mint_name=$1
	minted_cert=$session_dir/minted.pem
	minted_key=$session_dir/minted.key
	if ! openssl req -x509 -newkey ec \
		-pkeyopt ec_paramgen_curve:prime256v1 -noenc -days 1 \
		-subj "/O=ajo smoke test material/CN=$mint_name" \
		-addext "subjectAltName=DNS:$mint_name" \
		-keyout "$minted_key" -out "$minted_cert" \
		> "$session_dir/mint.log" 2>&1
	then
		die "cannot mint smoke-test TLS material for $mint_name"
	fi
	if ! minted_fingerprint=$(
		openssl x509 -in "$minted_cert" -noout -fingerprint -sha256
	); then
		die 'cannot fingerprint the minted smoke-test TLS material'
	fi
}

# Stand in for acme-client for exactly one assertion. The stand-in installs the
# material minted above and exits 0 -- the status the real binary uses to report
# that the certificate changed -- and it contacts nothing.
#
# The real binary is moved aside rather than overwritten, because the reboot that
# follows must find the image the builder produced. Nothing runs the wrapper
# again in this boot -- the failure branch already ran, before this one.
#
# It arrives as one remote printf with every line of the stand-in, and of the
# material it carries, as a separate single-quoted argument. There is no scp here
# and nothing pipes into ssh: guest_ssh captures its own output, so the harness
# keeps stdin.
shadow_acme_client() {
	shadow_label=$1
	shadow_quote="'"
	shadow_head="doas mv /usr/bin/acme-client /usr/bin/acme-client.real"
	shadow_head="$shadow_head && printf ${shadow_quote}%s\\n${shadow_quote}"
	shadow_tail=" | doas tee /usr/bin/acme-client > /dev/null"
	shadow_tail="$shadow_tail && doas chmod 0755 /usr/bin/acme-client"
	shadow_tail="$shadow_tail && printf STUB-OK"
	if ! shadow_body=$(
		awk -v cert="$minted_cert" -v key="$minted_key" '
			function emit(text) { printf " %c%s%c", 39, text, 39 }
			function pour(path,   lines, line, quote) {
				quote = sprintf("%c", 39)
				while ((getline line < path) > 0) {
					# A quote inside single quotes cannot be
					# escaped, so a file carrying one would be
					# reparsed in the guest rather than
					# written. Nothing openssl emits has one;
					# refuse instead of finding out.
					if (index(line, quote))
						return 0
					emit(line)
					lines++
				}
				return lines
			}
			BEGIN {
				emit("#!/bin/sh")
				emit("# Written by tests/smoke.sh in place of acme-client, and moved")
				emit("# back afterwards. It contacts nothing: it installs material")
				emit("# the harness minted and exits 0, the status the real binary")
				emit("# uses to report that the certificate changed.")
				emit("set -eu")
				emit("for stub_name; do :; done")
				emit("umask 077")
				emit("cat > /etc/ssl/ajo/\"$stub_name\".key <<\\AJO_SMOKE_KEY")
				if (!pour(key))
					exit 1
				emit("AJO_SMOKE_KEY")
				emit("cat > /etc/ssl/ajo/\"$stub_name\".pem <<\\AJO_SMOKE_CERT")
				if (!pour(cert))
					exit 1
				emit("AJO_SMOKE_CERT")
				emit("chmod 0600 /etc/ssl/ajo/\"$stub_name\".key")
				emit("chmod 0644 /etc/ssl/ajo/\"$stub_name\".pem")
			}
		' < /dev/null
	); then
		die "$shadow_label cannot build a stand-in from the minted TLS material"
	fi
	case $(guest_run "$shadow_head$shadow_body$shadow_tail") in
		*STUB-OK*) ;;
		*) die "$shadow_label could not put a stand-in in place of acme-client" ;;
	esac
}

# Checked rather than assumed, because a stand-in left behind is invisible: the
# rest of this boot would still pass, the periodic hook would still run, and the
# host would be reported as one whose renewal reaches a certificate authority.
restore_acme_client() {
	restore_label=$1
	guest_run 'doas mv -f /usr/bin/acme-client.real /usr/bin/acme-client' \
		>/dev/null
	case $(guest_run 'grep -Fq AJO_SMOKE_KEY /usr/bin/acme-client && printf STILL-STUBBED; test -e /usr/bin/acme-client.real && printf STILL-ASIDE') in
		*STILL-*)
			die "$restore_label could not put the real acme-client back"
			;;
	esac
}

# What the guest serves once the TLS block exists, which is also the only proof
# that the reload happened at all: before it, :443 was the baked default server
# and every handshake was refused.
assert_tls_site_is_served() {
	served_label=$1
	tls_probe "$metadata_hostname"
	[ "$tls_probe_status" -eq 0 ] ||
		die "$served_label refused a TLS handshake for its own name"
	[ -n "$tls_probe_fingerprint" ] ||
		die "$served_label served no readable certificate for its own name"
	[ "$tls_probe_fingerprint" = "$minted_fingerprint" ] ||
		die "$served_label served a certificate this harness never installed"
	case $tls_probe_status_line in
		'HTTP/1.1 '[23]??' '*) ;;
		*) die "$served_label did not answer its own name with the admin over TLS: $tls_probe_status_line" ;;
	esac
	# With the admin stopped, the block's own answer for an absent App.
	case $(guest_run 'podman stop admin >/dev/null && printf STOPPED') in
		*STOPPED*) ;;
		*) die "$served_label could not stop the admin" ;;
	esac
	tls_probe "$metadata_hostname"
	case $(guest_run 'exec 9> /var/lib/ajo-ops/deploy/lock && flock 9 && /usr/local/libexec/ajo/app-launch --resume admin 9>&- >/dev/null && printf RESUMED') in
		*RESUMED*) ;;
		*) die "$served_label could not resume the admin" ;;
	esac
	# 503 over TLS proves the error_page wiring: 502 mapped to @absent, and
	# @absent returning 503. Reading the block cannot tell an error_page that
	# maps from one naming a location nginx does not have.
	#
	# It does NOT prove the upstream address. Nothing listens on any closed
	# loopback port, so a proxy_pass to the wrong one yields the same 502 and the
	# same 503, byte for byte. What pins the port is tests/deploy.test.sh, which
	# reads it out of deploy.sh and requires every vhost in the image to agree.
	case $tls_probe_status_line in
		'HTTP/1.1 503'*) ;;
		*)
			# The status line alone is empty when the handshake worked and the
			# exchange did not, which is the same message for two very different
			# failures. Say what came back.
			if [ -f "$probe_exchange" ] && [ ! -L "$probe_exchange" ]
			then
				while IFS= read -r probe_line || [ -n "$probe_line" ]; do
					error "[tls] $probe_line"
				done <<EOF
$(tail -n 12 -- "$probe_exchange")
EOF
			fi
			die "$served_label did not answer its own name with 503 over TLS: $tls_probe_status_line"
			;;
	esac

	# The baked refusal is still the default server for unknown names.
	tls_probe unknown.example
	[ "$tls_probe_status" -ne 0 ] ||
		die "$served_label completed a TLS handshake for an unknown name"
}

# The host's SSH key fingerprints, served on its name over TLS, are what the
# key sshd offers hashes to: the check a client makes before its first SSH
# connection, with ssh-keyscan as the candidate.
assert_host_keys_served() {
	keys_label=$1
	tls_probe "$metadata_hostname" /.well-known/ajo/host-keys
	case $tls_probe_status_line in
		'HTTP/1.1 200 '*) ;;
		*) die "$keys_label did not serve the host key fingerprints over TLS: $tls_probe_status_line" ;;
	esac
	served_keys=$(awk '
		{ sub(/\r$/, "") }
		/^HTTP\// { response = 1 }
		response && body { print }
		response && $0 == "" { body = 1 }
	' "$probe_exchange")
	scanned_keys=$(
		ssh-keyscan -p "$command_port" -t ed25519 127.0.0.1 2>/dev/null |
			ssh-keygen -l -E sha256 -f - | awk '{ print "ssh-ed25519 " $2 }'
	) || die "$keys_label could not scan the host key"
	case $scanned_keys in
		'ssh-ed25519 SHA256:'?*) ;;
		*) die "$keys_label scanned no host key" ;;
	esac
	[ "$served_keys" = "$scanned_keys" ] ||
		die "$keys_label served fingerprints that are not the host key's: $served_keys"
	case $(guest_run 'ssh-keygen -l -E sha256 -f /etc/ssh/ssh_host_ed25519_key.pub') in
		*"256 ${scanned_keys#ssh-ed25519 } "*'(ED25519)'*) ;;
		*) die "$keys_label scanned a key that is not the host's" ;;
	esac
}

# assert_acme_authority <label> <authority> <directory>: the one authority
# first boot rendered from the metadata, and the local root present exactly
# when user-data gave it.
assert_acme_authority() {
	authority_label=$1
	authority_config=$(guest_run 'doas cat /etc/acme-client.conf')
	case $authority_config in
		*"authority $2 {
	api url \"$3\"
	account key \"/etc/acme/$2.pem\"
}"*) ;;
		*) die "$authority_label rendered another ACME authority: $authority_config" ;;
	esac
	authority_root=$(guest_run 'doas sha256sum /etc/acme/local-root.pem 2>&1')
	if [ "$2" = local ]; then
		case $authority_root in
			*"$user_data_root_sha256  /etc/acme/local-root.pem"*) ;;
			*) die "$authority_label did not install the root user-data gave: $authority_root" ;;
		esac
	else
		case $authority_root in
			*'No such file'*) ;;
			*) die "$authority_label kept a local root without user-data" ;;
		esac
	fi
}

# The renewal wrapper's success branch writes a TLS server block that nginx must
# load and serve. A stand-in replaces acme-client with material this harness
# minted, so this proves the wrapper and its block, not renewal: no authority,
# account key, order, challenge or renewal window is exercised.
assert_renewal_success_branch() {
	success_label=$1
	success_sites_before=$(guest_run 'doas ls /etc/nginx/http.d/ | tr "\n" " "')
	success_material_before=$(guest_run 'doas ls /etc/ssl/ajo/ | tr "\n" " "')
	mint_tls_material "$metadata_hostname"
	shadow_acme_client "$success_label"

	# No request before the name reaches this host: the stand-in would mint
	# material the moment it ran.
	case $(guest_run "doas /usr/local/libexec/ajo/renew-cert $metadata_hostname >/dev/null 2>&1; printf '|exit=%s|' \"\$?\"; doas ls /etc/ssl/ajo/") in
		'|exit=1|'*"$metadata_hostname.pem"*) die "$success_label requested a certificate before the name reached it" ;;
		'|exit=1|'*) ;;
		*) die "$success_label reported a certificate for a name that does not reach it" ;;
	esac
	reach_own_name

	# The status alone would be a false pass waiting to happen, the same way it
	# is on the failure branch: what separates a wrapper that ran to the end from
	# one that exited 0 somewhere earlier is that only the first says so. The
	# request names the host, as a deployment names its App.
	case $(guest_run "doas /usr/local/libexec/ajo/renew-cert $metadata_hostname 2>&1; printf '|exit=%s' \"\$?\"") in
		*"[ajo] cert-renewed host=$metadata_hostname"*'|exit=0') ;;
		*) die "$success_label renewal did not report the success branch" ;;
	esac

	case $(guest_run 'test -f /etc/nginx/http.d/20-tls.conf && printf SITE-OK') in
		*SITE-OK*) ;;
		*) die "$success_label wrote no TLS site on the success branch" ;;
	esac
	case $(guest_run 'cat /etc/nginx/http.d/20-tls.conf') in
		*"server_name $metadata_hostname;"*) ;;
		*) die "$success_label wrote a TLS site that does not name this host" ;;
	esac
	case $(guest_run 'doas nginx -t 2>&1 | tail -1') in
		*successful*) ;;
		*) die "$success_label TLS site left nginx invalid" ;;
	esac
	case $(guest_run 'doas rc-service nginx status 2>&1') in
		*started*) ;;
		*) die "$success_label did not leave nginx running after the reload" ;;
	esac

	assert_tls_site_is_served "$success_label"
	assert_host_keys_served "$success_label"

	# Port 80 now redirects the name to HTTPS, and never an ACME challenge.
	ingress_request "$metadata_hostname" "$session_dir/ingress-redirect"
	if ! grep -Eq 'HTTP/1\.[01] 308' "$session_dir/ingress-redirect" ||
		! grep -Fq "Location: https://$metadata_hostname/" "$session_dir/ingress-redirect"
	then
		die "$success_label did not redirect port 80 to HTTPS once served"
	fi
	# The admin's nested upload location, which carries bearer tokens, too.
	ingress_request "$metadata_hostname" "$session_dir/ingress-redirect-uploads" /api/uploads
	if ! grep -Eq 'HTTP/1\.[01] 308' "$session_dir/ingress-redirect-uploads" ||
		! grep -Fq "Location: https://$metadata_hostname/api/uploads" "$session_dir/ingress-redirect-uploads"
	then
		die "$success_label kept the admin uploads on plain HTTP once served"
	fi
	case $(guest_run "doas sh -c 'printf smoke > /var/www/acme/ajo-smoke' && wget -q -O - --max-redirect=0 http://$metadata_hostname/.well-known/acme-challenge/ajo-smoke; doas rm -f /var/www/acme/ajo-smoke") in
		smoke) ;;
		*) die "$success_label redirected or lost the ACME challenge path" ;;
	esac

	restore_acme_client "$success_label"
	# Everything this assertion put on the guest comes back off. The next one
	# plants the TLS state a snapshot-derived host arrives with and the reboot is
	# judged on exactly that, so a certificate left here would be judged as one
	# the host had legitimately obtained.
	#
	# Only what was not there before. The failure branch ran first and the real
	# acme-client mints the domain key before it ever contacts an authority, so
	# this host's own .key already existed; removing it by name would leave the
	# guest emptier than this assertion found it, which is a different lie from
	# leaving something behind but a lie all the same.
	success_removals="/etc/nginx/http.d/20-tls.conf /etc/nginx/ajo-https/$metadata_hostname.conf"
	for success_material in "$metadata_hostname.pem" "$metadata_hostname.key"; do
		case " $success_material_before " in
			*" $success_material "*) ;;
			*) success_removals="$success_removals /etc/ssl/ajo/$success_material" ;;
		esac
	done
	guest_run "doas rm -f $success_removals" >/dev/null
	guest_run 'doas nginx -s reload' >/dev/null
	forget_own_name
	# QEMU is killed rather than shut down, so a removal still in the guest's page
	# cache never reaches the image and the next boot would find what was deleted.
	guest_run 'doas sync' >/dev/null

	success_sites_after=$(guest_run 'doas ls /etc/nginx/http.d/ | tr "\n" " "')
	[ "$success_sites_before" = "$success_sites_after" ] ||
		die "$success_label left its TLS site behind: $success_sites_before -> $success_sites_after"
	success_material_after=$(guest_run 'doas ls /etc/ssl/ajo/ | tr "\n" " "')
	[ "$success_material_before" = "$success_material_after" ] ||
		die "$success_label left its TLS material behind: $success_material_before -> $success_material_after"
	assert_admin_answers "$success_label after the success branch"
}

# A preview link is a bearer, and only a real nginx can show where it goes: the
# shell tests stub nginx. The guard answers the link with a 303 to the fixed `/`
# that sets the cookie, so the App never sees the bearer in a URL; the cookie
# alone passes to the App, which never sees the cookie either; and a CRLF in the
# decoded path cannot split the redirect. Nothing listens on the fixture port
# except the one listener this assertion starts for the cookie case.
guard_request() {
	guest_run "{ printf '%b' '$1\\r\\n\\r\\n'; sleep 2; } | timeout 10 nc 127.0.0.1 80 | tr -d '\\r'"
}

assert_preview_guard() {
	guard_label=$1
	guard_sites_before=$(guest_run 'doas ls /etc/nginx/http.d/ | tr "\n" " "')
	guard_host=smoke.demo.$(guest_run 'cat /etc/hostname')
	guard_link=$(guest_run 'doas /usr/local/libexec/ajo/app-vhost smoke.demo 8089 2>&1')
	guard_secret=$(printf '%s\n' "$guard_link" |
		sed -n "s|^preview-link: https://$guard_host/?preview=\([0-9a-f]\{32\}\)\$|\1|p")
	[ -n "$guard_secret" ] || die "$guard_label rendered no preview link: $guard_link"
	case $(guest_run "doas ls -A /etc/nginx/ajo-guards | tr '\n' ' '") in
		"$guard_host.conf ") ;;
		*) die "$guard_label left a staged guard beside the published one" ;;
	esac
	case $(guest_run 'doas nginx -t 2>&1 | tail -1') in
		*successful*) ;;
		*) die "$guard_label preview guard left nginx invalid" ;;
	esac

	guard_cookie="Set-Cookie: ajo_preview=$guard_secret; Path=/; Secure; HttpOnly"
	for guard_path in / /%0d%0aSet-Cookie:x=1; do
		guard_response=$(guard_request "GET $guard_path?preview=$guard_secret HTTP/1.0\\r\\nHost: $guard_host")
		case $guard_response in
			'HTTP/1.1 303 '*) ;;
			*) die "$guard_label did not redirect the preview link at $guard_path" ;;
		esac
		guard_locations=$(printf '%s\n' "$guard_response" | grep -c '^Location:' || true)
		guard_cookies=$(printf '%s\n' "$guard_response" | grep -ci '^set-cookie:' || true)
		[ "$guard_locations" -eq 1 ] && [ "$guard_cookies" -eq 1 ] ||
			die "$guard_label split the redirect for $guard_path"
		printf '%s\n' "$guard_response" | grep -Fqx "$guard_cookie" ||
			die "$guard_label did not turn the preview link into its cookie"
		case $(printf '%s\n' "$guard_response" | grep '^Location:') in
			'Location: /' | "Location: http://$guard_host/") ;;
			*) die "$guard_label redirected the preview link somewhere other than /" ;;
		esac
	done
	case $(guard_request "GET / HTTP/1.0\\r\\nHost: $guard_host") in
		'HTTP/1.1 403 '*) ;;
		*) die "$guard_label served a preview without its credential" ;;
	esac

	# The fixture answers only once the request has arrived, as an App does:
	# an answer that wins the race lets nginx finish before it sends anything.
	guard_upstream=$(guest_run "rm -f /tmp/ajo-smoke-upstream
		{ { timeout 5 sh -c 'until [ -s /tmp/ajo-smoke-upstream ]; do sleep 0.1; done'
			printf 'HTTP/1.0 200 OK\\r\\nContent-Length: 2\\r\\n\\r\\nok'; sleep 2; } |
			timeout 10 nc -l -p 8089 > /tmp/ajo-smoke-upstream; } < /dev/null > /dev/null 2>&1 &
		sleep 1
		{ printf '%b' 'GET /page HTTP/1.0\\r\\nHost: $guard_host\\r\\nCookie: theme=dark; ajo_preview=$guard_secret; lang=en\\r\\n\\r\\n'; sleep 2; } |
			timeout 10 nc 127.0.0.1 80 | head -n 1 | tr -d '\\r'
		wait
		tr -d '\\r' < /tmp/ajo-smoke-upstream
		rm -f /tmp/ajo-smoke-upstream")
	case $guard_upstream in
		'HTTP/1.1 200 '*) ;;
		*) die "$guard_label did not pass the preview cookie through to the App" ;;
	esac
	printf '%s\n' "$guard_upstream" | grep -Fqx 'Cookie: theme=dark; lang=en' ||
		die "$guard_label did not forward the App's own cookies"
	case $guard_upstream in
		*ajo_preview*) die "$guard_label forwarded the preview bearer to the App" ;;
	esac

	guest_run "doas rm -f /etc/nginx/http.d/30-app-smoke.demo.conf /etc/nginx/ajo-guards/$guard_host.conf" >/dev/null
	guest_run 'doas nginx -s reload' >/dev/null
	guest_run 'doas sync' >/dev/null
	guard_sites_after=$(guest_run 'doas ls /etc/nginx/http.d/ | tr "\n" " "')
	[ "$guard_sites_before" = "$guard_sites_after" ] ||
		die "$guard_label left its preview site behind: $guard_sites_before -> $guard_sites_after"
}

# Booted-guest budgets, reported on every run; rows are name, type, unit,
# enforcement, comparator and limit. Platform RSS, the admin included, stays
# under 72 MiB, a tenant's share of a 512 MiB host. The root reserve follows the
# builder's mkfs.ext4 -m 1 on clone B, which is never resized, so a change to
# the image size or mkfs options must re-derive it. Service counts are pinned
# offline by build.test.sh.
guest_budgets='process_rss_sum_kib uint KiB hard le 73728
filesystem_reserved_kib uint KiB hard le 40960'

# The quietest thing this harness asks a guest, and it has to stay that way.
#
# What comes back is one line naming the shell ssh started, then two lines per
# process. The arithmetic happens here rather than in the guest for the same
# reason shadow_acme_client builds its stand-in here: a program poured through
# this channel cannot contain a single quote, and awk is nothing but single
# quotes. Keeping it on this side also puts it on the testable side of the
# guest_ssh seam, where a fabricated process table can be handed to it.
#
# Lines that match neither shape are ignored on purpose: a process that exits
# between the glob and the read leaves an error where its status was, and that is
# normal. What is not normal is a wholesale failure, and the END guards below are
# what separate the two -- init always has a resident set, and the shell that
# asked is always in the table it produced.
measure_guest_processes() {
	process_label=$1
	guest_process_rss_sum_kib=
	process_table=$(guest_run 'printf "self %s\n" $$; grep -H -e ^PPid: -e ^VmRSS: /proc/[0-9]*/status')
	# The measurement brings processes with it -- the sshd that took the
	# connection, the shell, the grep -- and charging the host for them would
	# put roughly 4 MiB of harness on a 23 MiB number. They are excluded by
	# ancestry: the chain from the shell upwards, stopping BEFORE the child of
	# init, plus anything whose parent is already on that chain. Stopping
	# before the child of init is the whole point of the walk: that process is
	# the listening sshd, it is part of what an idle host costs, and a rule
	# that swallowed it would quietly under-report every run.
	if ! guest_process_rss_sum_kib=$(
		printf '%s\n' "$process_table" | awk '
			function excluded(process_pid,   process_parent) {
				if (chain[process_pid])
					return 1
				process_parent = parent[process_pid]
				return chain[process_parent] ? 1 : 0
			}
			$1 == "self" && NF == 2 && $2 ~ /^[0-9]+$/ {
				self = $2
				self_seen++
				next
			}
			/^\/proc\/[0-9]+\/status:PPid:[[:blank:]]+[0-9]+$/ {
				split($0, field, "/")
				value = $0
				sub(/^[^:]*:PPid:[[:blank:]]*/, "", value)
				parent[field[3]] = value
				next
			}
			/^\/proc\/[0-9]+\/status:VmRSS:[[:blank:]]+[0-9]+ kB$/ {
				split($0, field, "/")
				value = $0
				sub(/^[^:]*:VmRSS:[[:blank:]]*/, "", value)
				sub(/ kB$/, "", value)
				resident[field[3]] = value
				next
			}
			END {
				if (self_seen != 1 || !(self in parent))
					exit 1
				if (!(1 in parent) || resident[1] + 0 <= 0)
					exit 1
				current = self
				for (step = 0; step < 128; step++) {
					chain[current] = 1
					if (parent[current] + 0 <= 1)
						break
					if (!(parent[current] in parent))
						break
					if (parent[parent[current]] + 0 <= 1)
						break
					current = parent[current]
				}
				# A parent cycle would otherwise be answered with
				# a plausible number.
				if (step >= 128)
					exit 1
				for (process_pid in parent)
					if (!excluded(process_pid))
						total += resident[process_pid]
				print total + 0
			}
		'
	); then
		die "$process_label produced no readable idle process table"
	fi
}

# Reserved blocks are disk no App can ever use, and the ext4 reserve percentage
# is observable in exactly one place: the superblock of a mounted root. The
# builder writes it with mkfs.ext4 -m 1 and nothing offline reads it back --
# tests/build.test.sh can only see that the string mkfs.ext4 appears at all.
#
# Measured on clone B, which is never resized, so the number is a property of the
# image rather than of whatever container size the harness chose.
measure_guest_filesystem() {
	filesystem_label=$1
	guest_filesystem_reserved_kib=
	filesystem_report=$(guest_run 'df -Pk /')
	# Matched, not counted. guest_ssh folds stderr into what it returns, so
	# anything the client has to say -- a first-connection notice, a warning --
	# arrives ahead of the answer, and a read fixed to the second line reads that
	# instead and blames the guest for an unreadable filesystem.
	if ! guest_filesystem_reserved_kib=$(
		printf '%s\n' "$filesystem_report" | awk '
			!valid && NF >= 6 && $6 == "/" && $2 ~ /^[0-9]+$/ &&
				$3 ~ /^[0-9]+$/ && $4 ~ /^[0-9]+$/ &&
				$2 > 0 && $2 >= $3 + $4 {
				print $2 - $3 - $4
				valid = 1
			}
			END { exit valid ? 0 : 1 }
		'
	); then
		die "$filesystem_label reported no readable root filesystem usage"
	fi
}

# One row, judged. The lookup is a case rather than a lookup table because a
# budget naming something nothing measures has to DIE here: an unset actual
# compares numerically as zero and would pass every le budget ever written, which
# is exactly how a budget becomes a decoration.
evaluate_guest_budget() {
	budget_label=$1
	# Intentional field splitting: the row is a fixed six-column record.
	# shellcheck disable=SC2086
	set -- $2
	if [ "$#" -ne 6 ] || [ "$2" != uint ]; then
		die "$budget_label declares a malformed guest budget row"
	fi
	budget_name=$1
	budget_unit=$3
	budget_enforcement=$4
	budget_comparator=$5
	budget_limit=$6
	case $budget_name in
		process_rss_sum_kib) budget_actual=$guest_process_rss_sum_kib ;;
		filesystem_reserved_kib)
			budget_actual=$guest_filesystem_reserved_kib
			;;
		*) die "$budget_label declares a guest budget nothing measures: $budget_name" ;;
	esac
	# Reported whether or not it is within budget. A budget nobody ever sees a
	# number for cannot be tightened by evidence, only guessed at again.
	log "$budget_label $budget_name=$budget_actual $budget_unit, budget $budget_enforcement $budget_comparator $budget_limit"
	case $budget_comparator in
		le)
			if [ "$budget_actual" -le "$budget_limit" ]; then
				return 0
			fi
			;;
		ge)
			if [ "$budget_actual" -ge "$budget_limit" ]; then
				return 0
			fi
			;;
		*) die "$budget_label declares an unknown guest budget comparator: $budget_comparator" ;;
	esac
	case $budget_enforcement in
		hard)
			die "$budget_label $budget_name=$budget_actual $budget_unit is outside its budget ($budget_comparator $budget_limit)"
			;;
		monitor)
			warning "$budget_label $budget_name=$budget_actual $budget_unit is outside its budget ($budget_comparator $budget_limit)"
			;;
		*) die "$budget_label declares an unknown guest budget enforcement: $budget_enforcement" ;;
	esac
}

# budget_row <name>: the one guest_budgets row a measurement is judged by.
budget_row() {
	printf '%s\n' "$guest_budgets" | awk -v name="$1" '$1 == name'
}

assert_filesystem_budget() {
	budgets_label=$1
	assert_owner_can_log_in "$budgets_label"
	measure_guest_filesystem "$budgets_label"
	evaluate_guest_budget "$budgets_label" "$(budget_row filesystem_reserved_kib)"
	assert_storage_floor "$budgets_label"
}

# Clone B boots with user-data naming a local authority.
assert_user_data_boot() {
	assert_filesystem_budget "$1"
	assert_acme_authority "$1" local "$user_data_directory"
}

# Processes first, before doas has run anything.
assert_process_budget() {
	budgets_label=$1
	assert_owner_can_log_in "$budgets_label"
	measure_guest_processes "$budgets_label"
	evaluate_guest_budget "$budgets_label" "$(budget_row process_rss_sum_kib)"
	assert_admin_answers "$budgets_label"
}

run_fault_boot() {
	fault_label=$1
	fault_slug=$2
	fault_imds_mode=$3
	fault_expected_reason=$4
	case $fault_slug in
		''|*[!a-z0-9-]*) die "$fault_label has an unsafe clone name" ;;
	esac
	fault_image=$session_dir/$fault_slug.qcow2
	fault_serial_log=$session_dir/$fault_slug.serial.log
	fault_qemu_log=$session_dir/$fault_slug.qemu.log
	fault_request_audit=$fault_serial_log.metadata-requests
	clone_image "$fault_image" "the pristine clone for $fault_label"
	AJO_IMDS_MODE=$fault_imds_mode
	export AJO_IMDS_MODE
	boot_clone \
		"$fault_label" \
		"$fault_image" \
		"$fault_serial_log" \
		"$fault_qemu_log"
	read_console_result "$fault_serial_log"
	assert_degraded_result \
		"$fault_label" \
		"$console_result_value" \
		"$fault_serial_log" \
		"$fault_expected_reason"
	assert_log_absent \
		"$fault_label reported access-ready" \
		'[ajo] access-ready'
	assert_log_absent \
		"$fault_label reported host-ready" \
		'[ajo] host-ready'
	assert_log_absent \
		"$fault_label reported result=ready" \
		'[ajo] result=ready'
	# Degraded before access: no Owner access, so no tenant and no seal.
	assert_metadata_not_sealed "$fault_label" "$fault_serial_log"
	assert_service_not_started sshd
}

if [ "$#" -ne 1 ] || [ -z "$1" ]; then
	usage_error
fi
case $0 in
	*/*) smoke_parent=${0%/*} ;;
	*) smoke_parent=. ;;
esac
if ! smoke_dir=$(CDPATH='' cd -- "$smoke_parent" 2>/dev/null && pwd -P)
then
	die 'cannot resolve the smoke-test directory'
fi
metadata_responder=$smoke_dir/metadata/digitalocean/index.php
if [ ! -f "$metadata_responder" ] || [ -L "$metadata_responder" ]; then
	die 'metadata responder is missing or unsafe'
fi
release_input=$1
if [ ! -d "$release_input" ] || [ -L "$release_input" ]; then
	die "release directory is missing or unsafe: $release_input"
fi
if ! release_dir=$(CDPATH='' cd -- "$release_input" 2>/dev/null && pwd -P)
then
	die "cannot resolve release directory: $release_input"
fi
# The checksums are checked from the parent, and cd to the empty parent of a
# directory under / would stay in the working directory.
case $release_dir in
	/*/*) ;;
	*) die "release directory is directly under /: $release_dir" ;;
esac

image_archive=$release_dir/image.raw.bz2
manifest=$release_dir/manifest.tsv
release_tag=${release_dir##*/}
if [ ! -f "$image_archive" ] || [ -L "$image_archive" ]; then
	die "release image is missing or not a regular file: $image_archive"
fi
if [ ! -f "$manifest" ] || [ -L "$manifest" ]; then
	die "release manifest is missing or not a regular file: $manifest"
fi

tab=$(printf '\tX')
tab=${tab%X}
if ! grep -Fqx -- "host_contract_ready${tab}true" "$manifest"; then
	die 'release manifest does not declare host_contract_ready true'
fi
if ! grep -Fqx -- "release${tab}$release_tag" "$manifest"; then
	die "release manifest does not name the release directory: $release_tag"
fi
release_host_contract=$(
	awk -F '\t' '
		$1 == "host_contract" && NF == 2 && $2 ~ /^[1-9][0-9]*$/ {
			value = $2
			count++
		}
		END {
			if (count == 1)
				print value
			else
				exit 1
		}
	' "$manifest"
) || die 'release manifest has no valid host contract'
built_image_size_bytes=$(
	awk -F '\t' '
		$1 == "virtual_size_bytes" && NF == 2 &&
		    $2 ~ /^[1-9][0-9]*$/ {
			value = $2
			count++
		}
		END {
			if (count == 1)
				print value
			else
				exit 1
		}
	' "$manifest"
) || die 'release manifest has no valid built virtual size'

require_commands \
	awk base64 bunzip2 cp grep kill mktemp openssl php qemu-img qemu-system-x86_64 \
	rm sha256sum sleep sort ssh ssh-keygen ssh-keyscan stat tail timeout wget

# checksums.sha256 names each asset under the release tag, so it is checked
# from the release directory's parent.
if ! release_sums=$(CDPATH='' cd -- "${release_dir%/*}" &&
	sha256sum -c "$release_tag/checksums.sha256" 2>&1)
then
	printf '%s\n' "$release_sums" >&2
	die 'the release does not match its checksums'
fi

trap cleanup EXIT
trap 'error "smoke test interrupted"; exit 1' HUP INT TERM
umask 077
session_dir=$(mktemp -d /tmp/ajo-smoke.XXXXXX) ||
	die 'cannot create private smoke-test session'
case $session_dir in
	/tmp/ajo-smoke.??????) ;;
	*) die 'mktemp returned an unsafe smoke-test session path' ;;
esac
chmod 0700 "$session_dir" ||
	die 'cannot secure private smoke-test session'
session_identity=$(path_identity "$session_dir") ||
	die 'cannot identify private smoke-test session'

owner_key=$session_dir/owner-key
if ! ssh-keygen -q -t ed25519 -N '' -f "$owner_key"; then
	die 'cannot generate the smoke-test Owner key'
fi
owner_public_key=$(
	awk '
		NR == 1 && $1 == "ssh-ed25519" && NF >= 2 {
			print $1 " " $2
			valid = 1
		}
		END { exit NR == 1 && valid ? 0 : 1 }
	' "$owner_key.pub"
) || die 'cannot read the smoke-test Owner public key'
# The user-data a local host gets: its ACME directory and the root that
# authenticates it, both public.
user_data_directory=https://169.254.0.3/directory
user_data_root=$session_dir/user-data-root.pem
if ! openssl req -x509 -newkey ec \
	-pkeyopt ec_paramgen_curve:prime256v1 -noenc -days 1 \
	-subj '/O=ajo smoke test material/CN=ajo smoke local root' \
	-addext 'basicConstraints=critical,CA:TRUE' \
	-keyout "$session_dir/user-data-root.key" -out "$user_data_root" \
	> "$session_dir/user-data-root.log" 2>&1
then
	die 'cannot mint the smoke-test local root'
fi
user_data_root_sha256=$(sha256sum < "$user_data_root") ||
	die 'cannot hash the smoke-test local root'
user_data_root_sha256=${user_data_root_sha256%% *}
AJO_TEST_USER_DATA=$(printf 'acme_directory %s\n' "$user_data_directory" &&
	cat "$user_data_root") || die 'cannot write the smoke-test user-data'
AJO_IMDS_MODE=normal
AJO_TEST_SSH_PUBLIC_KEY=$owner_public_key
export AJO_IMDS_MODE AJO_TEST_SSH_PUBLIC_KEY AJO_TEST_USER_DATA
metadata_requests_union=$session_dir/metadata-requests-union
: > "$metadata_requests_union" ||
	die 'cannot initialize the metadata request union'

pristine_image=$session_dir/pristine.raw
clone_a_image=$session_dir/clone-a.qcow2
clone_b_image=$session_dir/clone-b.qcow2
clone_a_first_log=$session_dir/clone-a-first.serial.log
clone_b_first_log=$session_dir/clone-b-first.serial.log
clone_a_second_log=$session_dir/clone-a-second.serial.log
clone_a_first_qemu_log=$session_dir/clone-a-first.qemu.log
clone_b_first_qemu_log=$session_dir/clone-b-first.qemu.log
clone_a_second_qemu_log=$session_dir/clone-a-second.qemu.log
clone_c_image=$session_dir/clone-c.qcow2
clone_c_first_log=$session_dir/clone-c-first.serial.log
clone_c_second_log=$session_dir/clone-c-second.serial.log
clone_c_first_qemu_log=$session_dir/clone-c-first.qemu.log
clone_c_second_qemu_log=$session_dir/clone-c-second.qemu.log

if ! bunzip2 -c "$image_archive" > "$pristine_image"; then
	die 'cannot decompress the release image'
fi
clone_image "$clone_a_image" 'clone A'
clone_image "$clone_b_image" 'clone B'
expanded_image_size_bytes=$((built_image_size_bytes * 2))
if [ "$expanded_image_size_bytes" -le "$built_image_size_bytes" ]; then
	die 'cannot derive a larger clone A container size'
fi
if ! qemu-img resize "$clone_a_image" "$expanded_image_size_bytes" \
	> "$session_dir/clone-a-resize.log" 2>&1
then
	die 'cannot expand clone A container before first boot'
fi

# Armed for one boot only. One guest is enough to prove Host selection, and every
# HTTP round trip is wall clock on a suite that already boots ten times.
boot_live_hook=assert_ingress_contract
boot_clone \
	'clone A first boot' \
	"$clone_a_image" \
	"$clone_a_first_log" \
	"$clone_a_first_qemu_log"
boot_live_hook=
clone_a_boot_duration_ms=$boot_duration_ms

assert_log_contains_both \
	'OpenRC did not start' \
	'OpenRC' \
	'is starting up'
assert_log_contains \
	'the root filesystem was not checked clean' \
	'root: clean'
assert_log_contains \
	'the ajo-server hostname was not applied' \
	'Setting hostname to ajo-server'
assert_log_contains \
	'loopback and eth0 networking did not start' \
	'Starting networking'
assert_log_contains_both \
	'a DHCP lease was not obtained' \
	'lease of' \
	'obtained from'
assert_log_contains \
	'the serial login prompt did not become ready' \
	'ajo-server login:'
assert_log_contains \
	'clone A first boot did not announce the admin it installed' \
	"[ajo] admin=https://$metadata_hostname"

assert_service_started sshd
# nginx now starts, but only behind rc_need="ajo-first-boot" and only after this
# boot rendered a vhost that `nginx -t` accepted. Before that it was prohibited
# outright, which was correct while there was no config for it to serve.
assert_service_started nginx
assert_service_not_started podman

[ -n "$clone_a_boot_duration_ms" ] ||
	die 'the serial login prompt had no observed boot duration'
log "observed boot duration: $clone_a_boot_duration_ms ms"

read_console_result "$clone_a_first_log"
clone_a_first_result=$console_result_value
clone_a_first_machine_id=$console_machine_id_value
clone_a_first_fingerprint=$console_fingerprint_value
read_host_ready "$clone_a_first_log"
clone_a_first_growth_occurred=$host_growth_occurred_value
clone_a_first_filesystem_size_bytes=$host_filesystem_size_bytes_value
assert_ready_result \
	'clone A first boot' \
	"$clone_a_first_result" \
	"$clone_a_first_log"
assert_access_result 'clone A first boot' "$clone_a_first_log"
assert_metadata_sealed 'clone A first boot' "$clone_a_first_log"
assert_identity_shape \
	'clone A first boot' \
	"$clone_a_first_machine_id" \
	"$clone_a_first_fingerprint"
if [ "$clone_a_first_growth_occurred" != yes ]; then
	die 'clone A first boot did not report one verified filesystem growth'
fi
if [ "$clone_a_first_filesystem_size_bytes" -le \
	"$built_image_size_bytes" ]
then
	die 'clone A root filesystem did not grow beyond its built size'
fi

# Clone B is never resized, so its reserved blocks are the image's and not the
# harness's. Its 2 GiB root is also below the import reserve, so it holds no
# admin: the process budget belongs to clone C. It is the host with user-data.
AJO_IMDS_MODE=user-data
boot_live_hook=assert_user_data_boot
boot_clone \
	'clone B first boot' \
	"$clone_b_image" \
	"$clone_b_first_log" \
	"$clone_b_first_qemu_log"
boot_live_hook=
AJO_IMDS_MODE=normal
read_console_result "$clone_b_first_log"
clone_b_first_result=$console_result_value
clone_b_first_machine_id=$console_machine_id_value
clone_b_first_fingerprint=$console_fingerprint_value
read_host_ready "$clone_b_first_log"
clone_b_first_growth_occurred=$host_growth_occurred_value
assert_ready_result \
	'clone B first boot' \
	"$clone_b_first_result" \
	"$clone_b_first_log"
assert_access_result 'clone B first boot' "$clone_b_first_log"
assert_metadata_sealed 'clone B first boot' "$clone_b_first_log"
if [ "$clone_b_first_growth_occurred" != no ]; then
	die 'unexpanded clone B did not report the verified storage no-op'
fi

# Armed for the reboot because clone A's first boot planted the material a
# snapshot-derived host would arrive with.
boot_live_hook=assert_foreign_tls_discarded
boot_clone \
	'clone A second boot' \
	"$clone_a_image" \
	"$clone_a_second_log" \
	"$clone_a_second_qemu_log"
boot_live_hook=
read_console_result "$clone_a_second_log"
clone_a_second_result=$console_result_value
clone_a_second_machine_id=$console_machine_id_value
clone_a_second_fingerprint=$console_fingerprint_value
read_host_ready "$clone_a_second_log"
clone_a_second_growth_occurred=$host_growth_occurred_value
clone_a_second_filesystem_size_bytes=$host_filesystem_size_bytes_value
assert_ready_result \
	'clone A second boot' \
	"$clone_a_second_result" \
	"$clone_a_second_log"
assert_access_result 'clone A second boot' "$clone_a_second_log"
assert_metadata_sealed 'clone A second boot' "$clone_a_second_log"
assert_log_contains \
	'clone A second boot did not announce the admin it kept' \
	"[ajo] admin=https://$metadata_hostname"
if [ "$clone_a_second_growth_occurred" != no ]; then
	die 'clone A reboot reported a second filesystem growth'
fi
if [ "$clone_a_second_filesystem_size_bytes" -ne \
	"$clone_a_first_filesystem_size_bytes" ]
then
	die 'clone A filesystem size changed across the verified no-op reboot'
fi

# Power lost the moment first boot reports, before local.d installs the admin:
# nothing may depend on the install having run, and the next boot installs it.
clone_image "$clone_c_image" 'clone C'
if ! qemu-img resize "$clone_c_image" "$expanded_image_size_bytes" \
	> "$session_dir/clone-c-resize.log" 2>&1
then
	die 'cannot expand clone C container before first boot'
fi
boot_stop_marker='[ajo] result='
boot_clone \
	'clone C interrupted boot' \
	"$clone_c_image" \
	"$clone_c_first_log" \
	"$clone_c_first_qemu_log"
boot_stop_marker=
read_console_result "$clone_c_first_log"
assert_ready_result \
	'clone C interrupted boot' \
	"$console_result_value" \
	"$clone_c_first_log"
! grep -Fq -- '[ajo] admin=' "$clone_c_first_log" ||
	die 'clone C interrupted boot installed the admin before it was cut off'
# Idle is the whole claim of the process budget: nothing but booting has
# touched clone C, whose whole service set is up, the admin included.
boot_live_hook=assert_process_budget
boot_clone \
	'clone C second boot' \
	"$clone_c_image" \
	"$clone_c_second_log" \
	"$clone_c_second_qemu_log"
boot_live_hook=
read_console_result "$clone_c_second_log"
assert_ready_result \
	'clone C second boot' \
	"$console_result_value" \
	"$clone_c_second_log"
assert_log_contains \
	'clone C second boot did not announce the admin it installed' \
	"[ajo] admin=https://$metadata_hostname"

failure_clone='clone B first boot'
serial_log=$clone_b_first_log
if [ -z "$clone_a_first_machine_id" ] ||
	[ -z "$clone_b_first_machine_id" ]
then
	if [ -z "$clone_a_first_machine_id" ]; then
		failure_clone='clone A first boot'
		serial_log=$clone_a_first_log
	fi
	die 'clone identity comparison requires non-empty machine-ids for clone A first boot and clone B first boot'
fi
if [ "$clone_a_first_machine_id" = "$clone_b_first_machine_id" ]; then
	die 'clone A and clone B reported the same machine-id'
fi

failure_clone='clone B first boot'
serial_log=$clone_b_first_log
if [ -z "$clone_a_first_fingerprint" ] ||
	[ -z "$clone_b_first_fingerprint" ]
then
	if [ -z "$clone_a_first_fingerprint" ]; then
		failure_clone='clone A first boot'
		serial_log=$clone_a_first_log
	fi
	die 'clone identity comparison requires non-empty host-key fingerprints for clone A first boot and clone B first boot'
fi
if [ "$clone_a_first_fingerprint" = "$clone_b_first_fingerprint" ]; then
	die 'clone A and clone B reported the same host-key fingerprint'
fi

failure_clone='clone A second boot'
serial_log=$clone_a_second_log
if [ -z "$clone_a_first_machine_id" ] ||
	[ -z "$clone_a_second_machine_id" ]
then
	if [ -z "$clone_a_first_machine_id" ]; then
		failure_clone='clone A first boot'
		serial_log=$clone_a_first_log
	fi
	die 'clone A reboot machine-id comparison requires non-empty values from both boots'
fi
if [ "$clone_a_first_machine_id" != "$clone_a_second_machine_id" ]; then
	die 'clone A rotated its machine-id across reboot'
fi

failure_clone='clone A second boot'
serial_log=$clone_a_second_log
if [ -z "$clone_a_first_fingerprint" ] ||
	[ -z "$clone_a_second_fingerprint" ]
then
	if [ -z "$clone_a_first_fingerprint" ]; then
		failure_clone='clone A first boot'
		serial_log=$clone_a_first_log
	fi
	die 'clone A reboot host-key fingerprint comparison requires non-empty values from both boots'
fi
if [ "$clone_a_first_fingerprint" != "$clone_a_second_fingerprint" ]; then
	die 'clone A rotated its host-key fingerprint across reboot'
fi

expected_requests='GET /metadata/v1/hostname
GET /metadata/v1/public-keys'
expected_three_hostname_requests='GET /metadata/v1/hostname
GET /metadata/v1/hostname
GET /metadata/v1/hostname'
expected_public_key_retries='GET /metadata/v1/hostname
GET /metadata/v1/public-keys
GET /metadata/v1/public-keys
GET /metadata/v1/public-keys'

run_fault_boot \
	'M6 slow IMDS hostname' \
	'm6-slow-imds-hostname' \
	slow \
	imds_hostname_fetch_exhausted
assert_boot_request_count \
	'M6 slow IMDS hostname' \
	"$fault_request_audit" \
	3
assert_boot_requests_sorted \
	'M6 slow IMDS hostname' \
	"$fault_request_audit" \
	"$expected_three_hostname_requests"

run_fault_boot \
	'M3 missing public keys' \
	'm3-missing-public-keys' \
	missing \
	imds_public_keys_fetch_exhausted
assert_boot_request_count \
	'M3 missing public keys' \
	"$fault_request_audit" \
	4
assert_boot_requests_sorted \
	'M3 missing public keys' \
	"$fault_request_audit" \
	"$expected_public_key_retries"
assert_boot_requests \
	'M3 missing public keys' \
	"$fault_request_audit" \
	"$expected_requests"

run_fault_boot \
	'M4 malformed public keys' \
	'm4-malformed-public-keys' \
	malformed \
	imds_public_keys_invalid
assert_boot_request_count \
	'M4 malformed public keys' \
	"$fault_request_audit" \
	2
assert_boot_requests_sorted \
	'M4 malformed public keys' \
	"$fault_request_audit" \
	"$expected_requests"

run_fault_boot \
	'M2 empty public keys' \
	'm2-empty-public-keys' \
	empty \
	imds_public_keys_empty
assert_boot_request_count \
	'M2 empty public keys' \
	"$fault_request_audit" \
	2
assert_boot_requests_sorted \
	'M2 empty public keys' \
	"$fault_request_audit" \
	"$expected_requests"

# user-data is data: a script is refused, not run, and access stays closed.
run_fault_boot \
	'M7 invalid user-data' \
	'm7-invalid-user-data' \
	user-data-invalid \
	imds_user_data_invalid
assert_boot_request_count \
	'M7 invalid user-data' \
	"$fault_request_audit" \
	3
expected_requests='GET /metadata/v1/hostname
GET /metadata/v1/public-keys
GET /metadata/v1/user-data'
assert_boot_requests_sorted \
	'M7 invalid user-data' \
	"$fault_request_audit" \
	"$expected_requests"

# The metadata contract is closed. Across all ten boots the guest must have
# requested the three allowlisted leaves and nothing else. The fixture records
# every request before deciding whether to serve it, so a request for a path
# outside the contract is recorded even though it is refused.
serial_log=$clone_a_first_log
failure_clone='clone A first boot'
if [ ! -s "$metadata_requests_union" ]; then
	die 'the guest requested no metadata at all'
fi
observed_requests=$(sort -u -- "$metadata_requests_union") ||
	die 'cannot read the metadata request audit'
if [ "$observed_requests" != "$expected_requests" ]; then
	error 'the guest requested metadata outside the closed contract'
	while IFS= read -r observed_request || [ -n "$observed_request" ]; do
		printf '[ajo] [error] [request] %s\n' "$observed_request" >&2
	done <<EOF
$observed_requests
EOF
	die 'metadata request set does not match the three allowlisted leaves'
fi

log 'smoke identity passed'
