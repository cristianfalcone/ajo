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
boot_timeout_ms=60000
boot_settle_seconds=2
metadata_instance_id=123456789
metadata_hostname=ajo-server
metadata_authorized_key_count=1
metadata_requests_union=
# Floor row B6 needs the harness to speak HTTP to the guest, which it never had
# to before: every other assertion reads the serial console. Loopback only, so
# nothing outside this machine can reach a booted test guest.
ingress_port=18080
# A command channel to the running guest. Every other assertion reads the serial
# console after the fact, which is enough for what a boot prints and useless for
# what it would do: the renewal wrapper has only ever been checked as source
# text, and a wrapper is exactly the kind of thing reading cannot judge.
#
# The key is the same Owner key the IMDS fixture hands the guest, so using it is
# also the first demonstration that key-only SSH access actually works, rather
# than that sshd_config contains the right directives.
command_port=18022
# The third forward, and the only one that carries TLS. Nothing answers on it for
# most of the suite: :443 is the baked refusal until a certificate exists, so this
# is idle except for the one assertion that drives the renewal wrapper's success
# branch and then asks what the guest actually serves.
tls_port=18443
boot_live_hook=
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

usage_error() {
	error 'usage: ./test/smoke.sh RELEASE_DIR'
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
				if (line !~ /^\[ajo\] result=[^ ]* machine_id=[^ ]* host_key_fingerprint=[^ ]* instance_id=[^ ]* hostname=[^ ]* authorized_key_count=[^ ]*$/) {
					invalid = 1
					next
				}
				if (split(line, field, " ") != 7) {
					invalid = 1
					next
				}
				result = field[2]
				machine = field[3]
				fingerprint = field[4]
				instance = field[5]
				hostname = field[6]
				key_count = field[7]
				sub(/^result=/, "", result)
				sub(/^machine_id=/, "", machine)
				sub(/^host_key_fingerprint=/, "", fingerprint)
				sub(/^instance_id=/, "", instance)
				sub(/^hostname=/, "", hostname)
				sub(/^authorized_key_count=/, "", key_count)
			}
			END {
				if (seen != 1 || invalid)
					exit 1
				printf "%s|%s|%s|%s|%s|%s\n",
					result, machine, fingerprint, instance, hostname, key_count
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
	console_instance_id_value=${console_fields%%|*}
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
	if [ "$console_instance_id_value" != "$metadata_instance_id" ]; then
		die "$result_label reported an unexpected instance id"
	fi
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
		"[ajo] access-ready instance_id=$metadata_instance_id hostname=$metadata_hostname authorized_key_count=$metadata_authorized_key_count" \
		"$result_log"
	then
		die "$result_label did not report access-ready"
	fi
	if ! awk '
		{
			line = $0
			sub(/\r$/, "", line)
			if (index(line, "[ajo] access-ready"))
				access_ready = NR
			if (index(line, "[ajo] host-ready"))
				host_ready = NR
		}
		END {
			exit access_ready && host_ready &&
				access_ready < host_ready ? 0 : 1
		}
	' "$result_log"
	then
		die "$result_label did not order access-ready before host-ready"
	fi
}

# Floor row B6: a tenant must not reach IMDS. The rule lives in the kernel and
# this harness only reads the serial console, so the console line is the
# observable. It must appear on EVERY boot, not only the first: the seal is
# re-applied each time, and a host-wide version of it once bricked the second
# boot -- ajo-first-boot re-reads IMDS on every boot, so a rule that blocks root
# degrades the host and OpenRC then refuses to start sshd.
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
	# The seal is the last thing first boot does. Published before the ready
	# receipt it would claim a boundary the host had not finished earning.
	if ! awk '
		{
			line = $0
			sub(/\r$/, "", line)
			if (index(line, "[ajo] access-ready")) access_ready = NR
			if (index(line, "[ajo] metadata-sealed")) sealed = NR
		}
		END { exit access_ready && sealed && access_ready < sealed ? 0 : 1 }
	' "$seal_log"
	then
		die "$seal_label sealed the metadata route before reporting access-ready"
	fi
}

# The other half of B6, and the reason a degraded host must NOT be sealed: it
# has to be able to retry, and ajo-first-boot needs IMDS to do that.
assert_metadata_not_sealed() {
	unsealed_label=$1
	unsealed_log=$2
	if grep -Fq -- '[ajo] metadata-sealed' "$unsealed_log"; then
		die "$unsealed_label sealed the metadata route without reaching ready"
	fi
}

# Floor row B6: an unknown Host and a direct-IP request must not select an App.
#
# The three cases go over :80 deliberately. With a 443 default server in place, a
# request to https://<ip>/ fails in the TLS layer on SNI before nginx ever looks
# at the Host header -- so a test that only checked "443 by IP fails" would pass
# for the wrong reason, and would keep passing if someone deleted the default
# server entirely.
#
# 444 closes the connection with no response line at all, so the client reports a
# transport failure rather than a status. That difference IS the assertion: the
# named vhost answers, everything else says nothing.
ingress_request() {
	request_host=$1
	request_output=$2
	set +e
	wget --quiet --tries=1 --timeout=10 --max-redirect=0 \
		--header="Host: $request_host" \
		--server-response \
		--output-document=/dev/null \
		"http://127.0.0.1:$ingress_port/" > "$request_output" 2>&1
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
tls_probe() {
	probe_name=$1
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
	printf 'GET / HTTP/1.1\r\nHost: %s\r\nConnection: close\r\n\r\n' \
		"$probe_name" |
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

# And the other half of B4: root stays shut, and the only method the server will
# entertain is a key. The refusal line ssh prints carries the method list the
# server itself advertised, which is why this asks for a denial rather than
# merely failing to log in -- a client that never tries proves nothing.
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

assert_ingress_answers() {
	answer_label=$1
	answer_host=$2
	ingress_request "$answer_host" "$session_dir/ingress-answer"
	# 503 is the honest answer while no App is deployed. The point is that this
	# Host got a status at all, when the others got nothing.
	if ! grep -Eq 'HTTP/1\.[01] 503' "$session_dir/ingress-answer"; then
		die "$answer_label did not answer Host $answer_host with a status"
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
	boot_dmi_serial=$5
	failure_clone=$boot_label
	serial_log=$boot_serial_log
	boot_duration_ms=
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
		-smbios "type=1,serial=$boot_dmi_serial" \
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
	# a boot costs about six seconds and there are already eight of them.
	if [ -n "${boot_live_hook:-}" ]; then
		"$boot_live_hook" "$boot_label"
	fi

	stop_qemu ||
		die "cannot stop $boot_label owned QEMU at the smoke timeout"
	if ! awk '{ print }' "$AJO_IMDS_AUDIT" >> "$metadata_requests_union"; then
		die "cannot accumulate $boot_label metadata request audit"
	fi
}

# Runs while the guest is still up. Named rather than inlined so a fault boot can
# leave it unset: a degraded host never starts nginx, and asserting HTTP against
# one would hang for the full timeout and then blame the wrong thing.
assert_ingress_contract() {
	ingress_label=$1
	assert_ingress_refuses "$ingress_label" 'unknown.example'
	assert_ingress_refuses "$ingress_label" "127.0.0.1:$ingress_port"
	assert_ingress_answers "$ingress_label" "$metadata_hostname"

	assert_owner_can_log_in "$ingress_label"
	assert_ssh_offers_keys_only "$ingress_label"
	assert_renewal_is_scheduled "$ingress_label"
	assert_renewal_fails_closed "$ingress_label"
	assert_renewal_success_branch "$ingress_label"
	plant_tls_material "$ingress_label"
}

# A snapshot-derived Droplet arrives with the whole filesystem of the host it was
# cloned from, and 20-tls.conf is the one file first boot never rewrote: it named
# the previous host and pointed at that host's certificate and private key, both
# of which came across too. This plants exactly that state so the next boot has
# something to be judged on.
#
# Two sites, not one. Deleting a certificate that belongs to this host every boot
# would be the worse bug -- the host would serve plain HTTP until 02:00 and
# nobody would connect it to a reboot -- so the case that must SURVIVE is planted
# alongside the case that must go.
plant_tls_material() {
	plant_label=$1
	guest_run 'doas mkdir -p /etc/ssl/ajo' >/dev/null
	for plant_name in other.example "$metadata_hostname"; do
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
	assert_ingress_answers "$discard_label" "$metadata_hostname"
}

# Scheduling costs no crontab edit because alpine-baselayout already run-parts
# /etc/periodic/daily. That is only true while crond is running and the hook is
# executable, and both are easy to lose silently.
assert_renewal_is_scheduled() {
	schedule_label=$1
	case $(guest_run 'doas rc-service crond status 2>&1') in
		*started*) ;;
		*) die "$schedule_label is not running crond, so nothing renews" ;;
	esac
	case $(guest_run 'test -x /etc/periodic/daily/ajo-renew-cert && printf HOOK-OK') in
		*HOOK-OK*) ;;
		*) die "$schedule_label has no executable daily renewal hook" ;;
	esac
	case $(guest_run 'doas grep -q "run-parts /etc/periodic/daily" /etc/crontabs/root && printf CRON-OK') in
		*CRON-OK*) ;;
		*) die "$schedule_label has no crontab running the periodic hooks" ;;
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
	# timer reach the wrapper without ordering a certificate to prove it.
	case $(guest_run 'doas run-parts /etc/periodic/daily 2>&1') in
		*'renew-cert: acme-client failed'*) ;;
		*) die "$renewal_label periodic run did not reach the renewal wrapper" ;;
	esac

	guest_run 'doas mv -f /etc/acme-client.conf.smoke /etc/acme-client.conf' >/dev/null
	assert_ingress_answers "$renewal_label after a failed renewal" "$metadata_hostname"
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
				emit("# Written by test/smoke.sh in place of acme-client, and moved")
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
	# 503 over TLS proves the error_page wiring: 502 mapped to @absent, and
	# @absent returning 503. Reading the block cannot tell an error_page that
	# maps from one naming a location nginx does not have.
	#
	# It does NOT prove the upstream address. Nothing listens on any closed
	# loopback port, so a proxy_pass to the wrong one yields the same 502 and the
	# same 503, byte for byte. What pins the port is test/deploy.test.sh, which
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

	# And the baked refusal is still the default server. ssl_reject_handshake has
	# been asserted as text since the day it was written; this is the first thing
	# that has ever made it refuse anything.
	tls_probe unknown.example
	[ "$tls_probe_status" -ne 0 ] ||
		die "$served_label completed a TLS handshake for an unknown name"
}

# The renewal wrapper has three outcomes and only two of them had ever run. The
# failure branch is asserted above; the branch that reports a change writes the
# TLS server block, and that block had been produced exactly once, on a live host,
# with nothing looking at it afterwards. An error_page that maps to a location
# nginx does not have surfaces first on a host that already holds a certificate,
# which is the worst possible place to find it.
#
# What this proves is the wrapper's success branch and the block it writes. It
# proves NOTHING about renewal: acme-client is moved aside and a stand-in installs
# material this harness minted, so no authority is contacted and the account key,
# the order, the challenge and the renewal window are all untouched. Floor row
# L16R stays deferred and nothing here arms it.
assert_renewal_success_branch() {
	success_label=$1
	success_sites_before=$(guest_run 'doas ls /etc/nginx/http.d/ | tr "\n" " "')
	success_material_before=$(guest_run 'doas ls /etc/ssl/ajo/ | tr "\n" " "')
	mint_tls_material "$metadata_hostname"
	shadow_acme_client "$success_label"

	# The status alone would be a false pass waiting to happen, the same way it
	# is on the failure branch: what separates a wrapper that ran to the end from
	# one that exited 0 somewhere earlier is that only the first says so.
	case $(guest_run 'doas /usr/local/libexec/ajo/renew-cert 2>&1; printf "|exit=%s" "$?"') in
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
	success_removals=/etc/nginx/http.d/20-tls.conf
	for success_material in "$metadata_hostname.pem" "$metadata_hostname.key"; do
		case " $success_material_before " in
			*" $success_material "*) ;;
			*) success_removals="$success_removals /etc/ssl/ajo/$success_material" ;;
		esac
	done
	guest_run "doas rm -f $success_removals" >/dev/null
	guest_run 'doas nginx -s reload' >/dev/null
	# QEMU is killed rather than shut down, so a removal still in the guest's page
	# cache never reaches the image and the next boot would find what was deleted.
	guest_run 'doas sync' >/dev/null

	success_sites_after=$(guest_run 'doas ls /etc/nginx/http.d/ | tr "\n" " "')
	[ "$success_sites_before" = "$success_sites_after" ] ||
		die "$success_label left its TLS site behind: $success_sites_before -> $success_sites_after"
	success_material_after=$(guest_run 'doas ls /etc/ssl/ajo/ | tr "\n" " "')
	[ "$success_material_before" = "$success_material_after" ] ||
		die "$success_label left its TLS material behind: $success_material_before -> $success_material_after"
	assert_ingress_answers \
		"$success_label after the success branch" "$metadata_hostname"
}

run_fault_boot() {
	fault_label=$1
	fault_slug=$2
	fault_dmi_serial=$3
	fault_imds_mode=$4
	fault_expected_reason=$5
	case $fault_slug in
		''|*[!a-z0-9-]*) die "$fault_label has an unsafe clone name" ;;
	esac
	fault_image=$session_dir/$fault_slug.qcow2
	fault_serial_log=$session_dir/$fault_slug.serial.log
	fault_qemu_log=$session_dir/$fault_slug.qemu.log
	fault_request_audit=$fault_serial_log.metadata-requests
	if ! cp -- "$pristine_image" "$fault_image"; then
		die "cannot create the pristine clone for $fault_label"
	fi
	AJO_IMDS_MODE=$fault_imds_mode
	export AJO_IMDS_MODE
	boot_clone \
		"$fault_label" \
		"$fault_image" \
		"$fault_serial_log" \
		"$fault_qemu_log" \
		"$fault_dmi_serial"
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
	# A degraded host must keep IMDS reachable: ajo-first-boot re-reads it on
	# every boot, and sealing a host that never reached ready would leave it
	# unable to retry -- with sshd refusing to start, so unable to be repaired.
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
metadata_responder=$smoke_dir/metadata/imds/index.php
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

image_archive=$release_dir/image.qcow2.bz2
manifest=$release_dir/manifest.tsv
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
	awk bunzip2 cmp cp grep kill mktemp openssl php qemu-img qemu-system-x86_64 \
	rm sleep sort ssh ssh-keygen stat tail timeout wget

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
AJO_IMDS_MODE=normal
AJO_TEST_SSH_PUBLIC_KEY=$owner_public_key
export AJO_IMDS_MODE AJO_TEST_SSH_PUBLIC_KEY
metadata_requests_union=$session_dir/metadata-requests-union
: > "$metadata_requests_union" ||
	die 'cannot initialize the metadata request union'

pristine_image=$session_dir/pristine.qcow2
clone_a_image=$session_dir/clone-a.qcow2
clone_b_image=$session_dir/clone-b.qcow2
clone_a_first_log=$session_dir/clone-a-first.serial.log
clone_b_first_log=$session_dir/clone-b-first.serial.log
clone_a_second_log=$session_dir/clone-a-second.serial.log
clone_a_first_qemu_log=$session_dir/clone-a-first.qemu.log
clone_b_first_qemu_log=$session_dir/clone-b-first.qemu.log
clone_a_second_qemu_log=$session_dir/clone-a-second.qemu.log

if ! bunzip2 -c "$image_archive" > "$pristine_image"; then
	die 'cannot decompress the release image'
fi
if ! cp -- "$pristine_image" "$clone_a_image"; then
	die 'cannot create clone A from the decompressed release image'
fi
if ! cp -- "$pristine_image" "$clone_b_image"; then
	die 'cannot create clone B from the decompressed release image'
fi
if ! cmp -s "$clone_a_image" "$clone_b_image"; then
	die 'clone A and clone B are not byte-identical before boot'
fi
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
# HTTP round trip is wall clock on a suite that already boots eight times.
boot_live_hook=assert_ingress_contract
boot_clone \
	'clone A first boot' \
	"$clone_a_image" \
	"$clone_a_first_log" \
	"$clone_a_first_qemu_log" \
	"$metadata_instance_id"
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
if [ "$clone_a_first_growth_occurred" != yes ]; then
	die 'clone A first boot did not report one verified filesystem growth'
fi
if [ "$clone_a_first_filesystem_size_bytes" -le \
	"$built_image_size_bytes" ]
then
	die 'clone A root filesystem did not grow beyond its built size'
fi

boot_clone \
	'clone B first boot' \
	"$clone_b_image" \
	"$clone_b_first_log" \
	"$clone_b_first_qemu_log" \
	"$metadata_instance_id"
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
	"$clone_a_second_qemu_log" \
	"$metadata_instance_id"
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
if [ "$clone_a_second_growth_occurred" != no ]; then
	die 'clone A reboot reported a second filesystem growth'
fi
if [ "$clone_a_second_filesystem_size_bytes" -ne \
	"$clone_a_first_filesystem_size_bytes" ]
then
	die 'clone A filesystem size changed across the verified no-op reboot'
fi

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
GET /metadata/v1/id
GET /metadata/v1/public-keys'
expected_id_request='GET /metadata/v1/id'
expected_three_id_requests='GET /metadata/v1/id
GET /metadata/v1/id
GET /metadata/v1/id'
expected_public_key_retries='GET /metadata/v1/hostname
GET /metadata/v1/id
GET /metadata/v1/public-keys
GET /metadata/v1/public-keys
GET /metadata/v1/public-keys'

run_fault_boot \
	'FC-1 DMI mismatch' \
	'fc-1-dmi-mismatch' \
	987654321 \
	normal \
	instance_id_dmi_mismatch
if [ "$console_instance_id_value" != "$metadata_instance_id" ]; then
	die 'FC-1 DMI mismatch did not report the parsed IMDS instance id'
fi
if [ "$console_authorized_key_count_value" != 0 ]; then
	die 'FC-1 DMI mismatch reported an installed Owner key'
fi
assert_identity_shape \
	'FC-1 DMI mismatch' \
	"$console_machine_id_value" \
	"$console_fingerprint_value"
assert_boot_requests \
	'FC-1 DMI mismatch' \
	"$fault_request_audit" \
	"$expected_id_request"

run_fault_boot \
	'M6 slow IMDS id' \
	'm6-slow-imds-id' \
	"$metadata_instance_id" \
	slow \
	imds_id_fetch_exhausted
if [ "$console_instance_id_value" != unavailable ]; then
	die 'M6 slow IMDS id did not report instance_id=unavailable'
fi
assert_boot_request_count \
	'M6 slow IMDS id' \
	"$fault_request_audit" \
	3
assert_boot_requests_sorted \
	'M6 slow IMDS id' \
	"$fault_request_audit" \
	"$expected_three_id_requests"

run_fault_boot \
	'M3 missing public keys' \
	'm3-missing-public-keys' \
	"$metadata_instance_id" \
	missing \
	imds_public_keys_fetch_exhausted
assert_boot_request_count \
	'M3 missing public keys' \
	"$fault_request_audit" \
	5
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
	"$metadata_instance_id" \
	malformed \
	imds_public_keys_invalid
assert_boot_request_count \
	'M4 malformed public keys' \
	"$fault_request_audit" \
	3
assert_boot_requests_sorted \
	'M4 malformed public keys' \
	"$fault_request_audit" \
	"$expected_requests"

run_fault_boot \
	'M2 empty public keys' \
	'm2-empty-public-keys' \
	"$metadata_instance_id" \
	empty \
	imds_public_keys_empty
assert_boot_request_count \
	'M2 empty public keys' \
	"$fault_request_audit" \
	3
assert_boot_requests_sorted \
	'M2 empty public keys' \
	"$fault_request_audit" \
	"$expected_requests"

# The metadata contract is closed. Across all eight boots the guest must have
# requested the three allowlisted leaves and nothing else -- above all never
# user-data, which the legacy path fetched and executed as root. The fixture
# records every request before deciding whether to serve it, so a request for a
# path outside the contract is recorded even though it is refused.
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
