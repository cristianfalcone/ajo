#!/bin/ash
# BusyBox awk/sh and generated configuration own the literal dollar expressions.
# shellcheck disable=SC2016
set -u

LC_ALL=C
PATH=/usr/sbin:/usr/bin:/sbin:/bin
export LC_ALL PATH
umask 077

machine_id_path=/etc/machine-id
host_key_path=/etc/ssh/ssh_host_ed25519_key
host_public_path=$host_key_path.pub
authorized_keys_path=/home/ajo-ops/.ssh/authorized_keys
hostname_path=/etc/hostname
state_path=/var/lib/ajo-state/host.tsv
# The host key fingerprints nginx serves on the host name over HTTPS.
host_keys_path=/var/lib/ajo-state/host-keys
# Let's Encrypt, unless user-data names another authority and the one root
# that authenticates it (a local host's CA). Only acme-client trusts that root.
AJO_ACME_AUTHORITY=letsencrypt
AJO_ACME_DIRECTORY=https://acme-v02.api.letsencrypt.org/directory
acme_root_path=/etc/acme/local-root.pem
IMDS_BASE_URL=http://169.254.169.254/metadata/v1
IMDS_ATTEMPT_LIMIT=3
IMDS_CONNECT_TIMEOUT_SECONDS=1
IMDS_READ_TIMEOUT_SECONDS=2
IMDS_DEADLINE_SECONDS=5
IMDS_RETRY_DELAY_SECONDS=1
IMDS_HOSTNAME_MAX_BYTES=64
IMDS_PUBLIC_KEYS_MAX_BYTES=16384
IMDS_PUBLIC_KEY_MAX_BYTES=4096
IMDS_PUBLIC_KEY_MAX_COUNT=16
IMDS_USER_DATA_MAX_BYTES=8192
machine_id=
host_key_fingerprint=
applied_hostname=unavailable
authorized_key_count=0
growth_occurred=unavailable
filesystem_size_bytes=unavailable
grow_failure_reason=
metadata_work_dir=
metadata_fetch_fifo=
metadata_fetch_status_path=
metadata_public_keys_path=
metadata_key_line_path=
metadata_key_fingerprint_path=

# shellcheck source=lib.sh
. /usr/local/libexec/ajo/lib.sh || exit 1

error() {
	printf '[ajo] [error] %s\n' "$*" >&2
}

console_result() {
	printf '[ajo] result=%s machine_id=%s host_key_fingerprint=%s hostname=%s authorized_key_count=%s\n' \
		"$1" "$machine_id" "$host_key_fingerprint" \
		"$applied_hostname" "$authorized_key_count"
}

host_ready() {
	printf '[ajo] host-ready growth_occurred=%s filesystem_size_bytes=%s\n' \
		"$growth_occurred" "$filesystem_size_bytes"
}

validate_machine_id() {
	validated_machine_id_path=$1
	if [ ! -f "$validated_machine_id_path" ] ||
		[ -L "$validated_machine_id_path" ]
	then
		return 1
	fi
	validated_machine_id_size=$(
		/bin/busybox stat -c '%s' -- "$validated_machine_id_path"
	) || return 1
	[ "$validated_machine_id_size" -eq 33 ] || return 1
	/bin/busybox awk '
		NR == 1 {
			valid = length($0) == 32 && $0 !~ /[^0-9a-f]/
		}
		END { exit NR == 1 && valid ? 0 : 1 }
	' "$validated_machine_id_path"
}

host_fingerprint() {
	fingerprint_path=$1
	fingerprint_output=$(
		/usr/bin/ssh-keygen -l -E sha256 -f "$fingerprint_path" 2>/dev/null
	) || return 1
	case $fingerprint_output in
		'256 SHA256:'*' (ED25519)') ;;
		*) return 1 ;;
	esac
	fingerprint_value=${fingerprint_output#* }
	fingerprint_value=${fingerprint_value%% *}
	case $fingerprint_value in
		SHA256:*) ;;
		*) return 1 ;;
	esac
	case ${fingerprint_value#SHA256:} in
		''|*[!A-Za-z0-9+/=]*) return 1 ;;
	esac
	printf '%s\n' "$fingerprint_value"
}

validate_host_key_pair() {
	validated_private_path=$1
	validated_public_path=$2
	if [ ! -f "$validated_private_path" ] ||
		[ -L "$validated_private_path" ] ||
		[ ! -f "$validated_public_path" ] ||
		[ -L "$validated_public_path" ]
	then
		return 1
	fi
	validated_private_state=$(
		/bin/busybox stat -c '%u:%g:%a:%F' -- "$validated_private_path"
	) || return 1
	[ "$validated_private_state" = '0:0:600:regular file' ] || return 1
	validated_public_state=$(
		/bin/busybox stat -c '%u:%g:%a:%F' -- "$validated_public_path"
	) || return 1
	[ "$validated_public_state" = '0:0:644:regular file' ] || return 1
	# ssh-keygen -y echoes the comment stored in the private key, so both sides
	# are reduced to type and blob before they are compared.
	derived_public=$(
		/usr/bin/ssh-keygen -y -f "$validated_private_path" 2>/dev/null |
			/bin/busybox awk '
				NR == 1 && $1 == "ssh-ed25519" && NF >= 2 {
					print $1 " " $2
					valid = 1
				}
				END { exit NR == 1 && valid ? 0 : 1 }
			'
	) || return 1
	stored_public=$(
		/bin/busybox awk '
			NR == 1 && $1 == "ssh-ed25519" && NF >= 2 {
				print $1 " " $2
				valid = 1
			}
			END { exit NR == 1 && valid ? 0 : 1 }
		' "$validated_public_path"
	) || return 1
	[ "$derived_public" = "$stored_public" ] || return 1
	host_fingerprint "$validated_public_path" >/dev/null
}

validate_authorized_keys() {
	validated_keys_path=$1
	if [ ! -f "$validated_keys_path" ] || [ -L "$validated_keys_path" ]; then
		return 1
	fi
	validated_keys_size=$(
		/bin/busybox stat -c '%s' -- "$validated_keys_path"
	) || return 1
	if [ "$validated_keys_size" -lt 1 ] ||
		[ "$validated_keys_size" -gt "$IMDS_PUBLIC_KEYS_MAX_BYTES" ]
	then
		return 1
	fi
	if ! /bin/busybox awk '
		/[^ -~]/ { invalid = 1 }
		END { exit invalid ? 1 : 0 }
	' "$validated_keys_path"
	then
		return 1
	fi

	validated_key_count=0
	while IFS= read -r validated_key_line ||
		[ -n "$validated_key_line" ]
	do
		validated_key_count=$((validated_key_count + 1))
		if [ "$validated_key_count" -gt "$IMDS_PUBLIC_KEY_MAX_COUNT" ]; then
			return 1
		fi
		validated_key_size=${#validated_key_line}
		if [ "$validated_key_size" -lt 1 ] ||
			[ "$validated_key_size" -gt "$IMDS_PUBLIC_KEY_MAX_BYTES" ]
		then
			return 1
		fi
		if ! printf '%s\n' "$validated_key_line" > "$metadata_key_line_path"; then
			return 1
		fi
		if ! /usr/bin/ssh-keygen -l -f "$metadata_key_line_path" \
			> "$metadata_key_fingerprint_path" 2>/dev/null
		then
			return 1
		fi
		if ! /bin/busybox awk '
			NR == 1 { valid = NF >= 2 }
			END { exit NR == 1 && valid ? 0 : 1 }
		' "$metadata_key_fingerprint_path"
		then
			return 1
		fi
	done < "$validated_keys_path"
	[ "$validated_key_count" -ge 1 ] || return 1
	printf '%s\n' "$validated_key_count"
}

# validate_user_data <path>: user-data is data, never run. Its one format is
# the ACME directory URL on a first line `acme_directory <https URL>`, then
# exactly one PEM certificate: the root that authenticates that directory.
# The URL grammar keeps it a literal inside acme-client.conf's quotes.
validate_user_data() {
	/bin/busybox awk '
		/[^ -~]/ { invalid = 1 }
		NR == 1 {
			directory = length($0) <= 256 &&
				$0 ~ /^acme_directory https:\/\/[A-Za-z0-9.-]+(:[0-9]+)?(\/[A-Za-z0-9._~\/-]*)?$/
		}
		NR == 2 { begin = $0 == "-----BEGIN CERTIFICATE-----" }
		NR > 2 {
			if (end)
				invalid = 1
			else if ($0 == "-----END CERTIFICATE-----")
				end = NR
			else if (length($0) > 64 || $0 !~ /^[A-Za-z0-9+\/]+=*$/)
				invalid = 1
		}
		END { exit !invalid && directory && begin && end > 3 ? 0 : 1 }
	' "$1"
}

prepare_metadata_work() {
	metadata_work_dir=$(
		/bin/busybox mktemp -d /tmp/ajo-first-boot.XXXXXX
	) || return 1
	case $metadata_work_dir in
		/tmp/ajo-first-boot.??????) ;;
		*) return 1 ;;
	esac
	metadata_work_state=$(
		/bin/busybox stat -c '%u:%g:%a:%F' -- "$metadata_work_dir"
	) || return 1
	[ "$metadata_work_state" = '0:0:700:directory' ] || return 1
	metadata_key_line_path=$metadata_work_dir/key-line
	metadata_key_fingerprint_path=$metadata_work_dir/key-fingerprint
}

cleanup_metadata_work() {
	[ -n "$metadata_work_dir" ] || return 0
	case $metadata_work_dir in
		/tmp/ajo-first-boot.??????) ;;
		*) return 1 ;;
	esac
	if [ ! -d "$metadata_work_dir" ] || [ -L "$metadata_work_dir" ]; then
		return 1
	fi
	if ! /bin/busybox rm -rf -- "$metadata_work_dir"; then
		return 1
	fi
	[ ! -e "$metadata_work_dir" ] || return 1
	metadata_work_dir=
	metadata_fetch_fifo=
	metadata_fetch_status_path=
	metadata_public_keys_path=
	metadata_key_line_path=
	metadata_key_fingerprint_path=
}

render_acme_authority() {
	acme_authority=$1
	acme_url=$2
	acme_target=$3
	acme_temp=$acme_target.ajo
	if ! {
		printf '%s\n' \
			"authority $acme_authority {" \
			"	api url \"$acme_url\"" \
			"	account key \"/etc/acme/$acme_authority.pem\"" \
			"}"
		acme_domain "$applied_hostname" "$acme_authority"
	} > "$acme_temp"
	then
		/bin/busybox rm -f -- "$acme_temp"
		return 1
	fi
	if ! /bin/busybox chmod 0600 "$acme_temp" ||
		! /bin/busybox chown 0:0 "$acme_temp" ||
		! /bin/busybox mv -f "$acme_temp" "$acme_target"
	then
		/bin/busybox rm -f -- "$acme_temp"
		return 1
	fi
	/bin/busybox sync "$acme_target"
}

# Preserve generated names and exact verified aliases from this host's private
# registry. A cloned registry never authorizes names under a new host identity.
discard_foreign_tls() {
	domain_allowed=$(domain_names) || return 1
	for domain_site in /etc/nginx/http.d/40-domain-*.conf; do
		[ -e "$domain_site" ] || { [ ! -L "$domain_site" ] || return 1; continue; }
		[ -f "$domain_site" ] && [ ! -L "$domain_site" ] || return 1
		domain_site_name=$(/bin/busybox awk '$1 == "server_name" { sub(/;$/, "", $2); print $2 }' "$domain_site") || return 1
		domain_site_expected=$(domain_vhost "$domain_site_name") || return 1
		if [ "$domain_site" != "$domain_site_expected" ] ||
			! domain_current || ! printf '%s' "$domain_state" | jq -e --arg name "$domain_site_name" \
			'.entries[] | select(.name == $name and .verified)' >/dev/null; then
			/bin/busybox rm -f -- "$domain_site" || return 1
		fi
	done
	tls_site=/etc/nginx/http.d/20-tls.conf
	if [ -e "$tls_site" ] || [ -L "$tls_site" ]; then
		[ -f "$tls_site" ] && [ ! -L "$tls_site" ] || return 1
		tls_names=$(/bin/busybox awk '$1 == "server_name" { sub(/;$/, "", $2); print $2 }' "$tls_site") || return 1
		for tls_name in $tls_names; do
			case $tls_name in "$applied_hostname" | *".$applied_hostname") continue ;; esac
			if ! printf '%s\n' "$domain_allowed" | /bin/busybox grep -Fxq "$tls_name"; then
				/bin/busybox rm -f -- "$tls_site" || return 1
				printf '[ajo] discarded a TLS site issued to another host\n'
				break
			fi
		done
	fi
	for tls_material in /etc/ssl/ajo/*; do
		if [ ! -e "$tls_material" ] && [ ! -L "$tls_material" ]; then continue; fi
		case ${tls_material##*/} in
			"$applied_hostname.pem" | "$applied_hostname.key" | \
			*".$applied_hostname.pem" | *".$applied_hostname.key") continue ;;
		esac
		tls_leaf=${tls_material##*/}
		case $tls_leaf in
			*.pem | *.key)
				if printf '%s\n' "$domain_allowed" | /bin/busybox grep -Fxq "${tls_leaf%.*}"; then continue; fi
				;;
		esac
		/bin/busybox rm -rf -- "$tls_material" || return 1
		printf '[ajo] discarded TLS material for another host\n'
	done
}

render_ingress_site() {
	# shellcheck source=domain.sh
	. /usr/local/libexec/ajo/domain
	domain_lock && domain_recover boot && domain_load || return 1
	# Render the metadata-selected hostname and its public ACME challenge path.
	# An absent App returns 503; unknown hosts remain rejected by the default vhost.
	ingress_site_temp=/etc/nginx/http.d/10-host.conf.ajo
	if ! {
		printf '%s\n' \
			"server {" \
			"	listen 80;" \
			"	listen [::]:80;" \
			"	server_name $applied_hostname;" \
			"	limit_conn ajo_per_ip 32;" \
			"	set \$ajo_app_cookie \$http_cookie;" \
			"	location /.well-known/acme-challenge/ {" \
			"		alias /var/www/acme/;" \
			"	}"
		proxy_location 8080 "$applied_hostname"
		printf '}\n'
	} > "$ingress_site_temp"
	then
		/bin/busybox rm -f -- "$ingress_site_temp"
		return 1
	fi
	if ! /bin/busybox chmod 0644 "$ingress_site_temp" ||
		! /bin/busybox chown 0:0 "$ingress_site_temp" ||
		! /bin/busybox mv -f "$ingress_site_temp" /etc/nginx/http.d/10-host.conf
	then
		/bin/busybox rm -f -- "$ingress_site_temp"
		return 1
	fi
	/bin/busybox sync /etc/nginx/http.d/10-host.conf || return 1

	discard_foreign_tls || return 1
	# A kept or discarded TLS site decides which names redirect to HTTPS.
	https_redirects || return 1

	# The init script does this before its own `nginx -t`, and so must we: nginx
	# resolves the pid directory while parsing, so checking a config without it
	# fails for a reason that has nothing to do with the config.
	/bin/busybox mkdir -p /run/nginx || return 1
	/bin/busybox chown nginx:nginx /run/nginx || return 1

	# Fail closed on the config, not on the first request. OpenRC starts nginx
	# only after this service succeeds, so a config that cannot parse must stop
	# the host from reporting ready rather than leave nginx dead behind a host
	# that says it is fine.
	#
	# And say WHY. A fail-closed step that swallows its diagnostic turns a
	# one-line config error into a boot that degrades with no explanation.
	ingress_check_output=/tmp/ajo-nginx-check
	if ! /usr/sbin/nginx -t > "$ingress_check_output" 2>&1; then
		while IFS= read -r ingress_check_line || [ -n "$ingress_check_line" ]; do
			printf '[ajo] [error] nginx: %s\n' "$ingress_check_line" >&2
		done < "$ingress_check_output"
		/bin/busybox rm -f -- "$ingress_check_output"
		return 1
	fi
	/bin/busybox rm -f -- "$ingress_check_output"

	# The ACME configuration is rendered here for the same reason the vhost is:
	# it needs the host's name, and the name only exists after the metadata
	# service has been read.
	#
	# One file, one authority: Let's Encrypt, or the one user-data names. The
	# same rendering serves both, so neither is a dormant path.
	render_acme_authority "$AJO_ACME_AUTHORITY" "$AJO_ACME_DIRECTORY" \
		/etc/acme-client.conf || return 1

	exec 8>&-
	printf '[ajo] ingress-ready host=%s\n' "$applied_hostname"
}

seal_metadata_route() {
	# Block metadata access for the operator UID, including rootless pasta traffic.
	# Root must retain access because first boot verifies metadata on every reboot.
	if ! /usr/sbin/iptables -C OUTPUT -d 169.254.169.254/32 \
		-m owner --uid-owner 1000 -j DROP 2>/dev/null
	then
		/usr/sbin/iptables -A OUTPUT -d 169.254.169.254/32 \
			-m owner --uid-owner 1000 -j DROP || return 1
	fi
	/usr/sbin/iptables -C OUTPUT -d 169.254.169.254/32 \
		-m owner --uid-owner 1000 -j DROP 2>/dev/null || return 1

	# Persist it, so the seal survives a reboot: the iptables service restores
	# this file from the boot runlevel, before networking comes up in default.
	seal_temp=/etc/iptables/rules-save.ajo
	if ! /usr/sbin/iptables-save > "$seal_temp"; then
		/bin/busybox rm -f -- "$seal_temp"
		return 1
	fi
	if ! /bin/busybox grep -Fq '169.254.169.254' "$seal_temp"; then
		/bin/busybox rm -f -- "$seal_temp"
		return 1
	fi
	if ! /bin/busybox chmod 0644 "$seal_temp" ||
		! /bin/busybox chown 0:0 "$seal_temp" ||
		! /bin/busybox mv -f "$seal_temp" /etc/iptables/rules-save
	then
		/bin/busybox rm -f -- "$seal_temp"
		return 1
	fi
	/bin/busybox sync /etc/iptables/rules-save || return 1
	/bin/busybox grep -Fq '169.254.169.254' /etc/iptables/rules-save || return 1
	# The kernel rule is the only evidence this boundary is up, and the console
	# is the only thing the boot test can read. An Owner watching a first boot
	# wants to know the tenant boundary came up too, so this is operational
	# output rather than a line added to make a test possible.
	printf '[ajo] metadata-sealed uid=1000 address=169.254.169.254\n'
}

# grow_step <reason> <command>...: runs one growth command; on failure its
# output goes to the console and <reason> to the degraded state.
grow_step() {
	grow_failure_reason=$1
	shift
	if grow_output=$("$@" 2>&1); then
		return 0
	fi
	while IFS= read -r grow_line; do
		error "$grow_failure_reason: $grow_line"
	done <<EOF
$grow_output
EOF
	return 1
}

# Grows the root partition and its filesystem to the end of the disk. The
# destructive target comes from the kernel: the partition that holds / by its
# device number and the disk above it in sysfs, never a guessed device name.
grow_root_filesystem() {
	grow_failure_reason=root_storage_unrecognized
	root_number=$(/bin/busybox mountpoint -d /) || return 1
	partition_sys=$(/bin/busybox readlink -f "/sys/dev/block/$root_number") || return 1
	# Only partition 1. sysfs numbers partitions, never disks, and puts each
	# partition under its whole disk.
	[ "$(/bin/busybox cat "$partition_sys/partition")" = 1 ] || return 1
	disk_sys=${partition_sys%/*}
	disk=/dev/${disk_sys##*/}
	partition=/dev/${partition_sys##*/}
	[ -b "$disk" ] && [ -b "$partition" ] || return 1
	disk_sectors=$(/bin/busybox cat "$disk_sys/size") &&
		partition_start=$(/bin/busybox cat "$partition_sys/start") &&
		partition_sectors=$(/bin/busybox cat "$partition_sys/size") || return 1
	grown=no
	# A grown partition ends at the last usable sector, before the 33-sector
	# backup GPT; less than 1 MiB beyond that is alignment, not room to grow.
	if [ $((disk_sectors - partition_start - partition_sectors)) -ge $((33 + 2048)) ]; then
		grow_step gpt_backup_relocation_failed /sbin/sfdisk --lock=yes \
			--no-reread --no-tell-kernel --relocate gpt-bak-std "$disk" || return 1
		grow_step root_partition_resize_failed /sbin/sfdisk --lock=yes \
			--no-reread --no-tell-kernel -N 1 "$disk" <<EOF || return 1
, +
EOF
		grow_step root_partition_reread_failed /usr/sbin/partx --update --nr 1 "$disk" || return 1
		grown=yes
	fi
	# A no-op when the filesystem fills the partition; otherwise it also finishes
	# a growth that an earlier boot was interrupted in.
	grow_step root_filesystem_resize_failed /usr/sbin/resize2fs "$partition" || return 1
	grow_failure_reason=root_filesystem_geometry_unreadable
	geometry=$(/usr/sbin/dumpe2fs -h "$partition" 2>/dev/null) || return 1
	filesystem_bytes=$(printf '%s\n' "$geometry" | /bin/busybox awk -F ':' '
		$1 == "Block count" { count = $2 + 0 }
		$1 == "Block size" { size = $2 + 0 }
		END { if (!count || !size) exit 1; printf "%.0f\n", count * size }
	') || return 1
	growth_occurred=$grown
	filesystem_size_bytes=$filesystem_bytes
}

# fetch_metadata_leaf <leaf> <max bytes> <output>: 0 with the leaf's bytes in
# <output>, 2 when it is larger than <max bytes>, 3 when the service answers
# that the optional user-data leaf does not exist, 1 on any other failure
# once the attempts are spent.
fetch_metadata_leaf() {
	metadata_leaf=$1
	metadata_max_bytes=$2
	metadata_output_path=$3
	case $metadata_leaf in
		hostname|public-keys|user-data) ;;
		*) return 1 ;;
	esac
	case $metadata_output_path in
		"$metadata_work_dir"/*) ;;
		*) return 1 ;;
	esac
	metadata_url=$IMDS_BASE_URL/$metadata_leaf
	metadata_capture_bytes=$((metadata_max_bytes + 1))
	metadata_attempt=1
	while [ "$metadata_attempt" -le "$IMDS_ATTEMPT_LIMIT" ]; do
		metadata_fetch_fifo=$metadata_work_dir/fetch.fifo
		metadata_fetch_status_path=$metadata_work_dir/fetch.status
		if [ -e "$metadata_fetch_fifo" ] ||
			[ -L "$metadata_fetch_fifo" ] ||
			[ -e "$metadata_fetch_status_path" ] ||
			[ -L "$metadata_fetch_status_path" ] ||
			[ -e "$metadata_output_path" ] ||
			[ -L "$metadata_output_path" ]
		then
			return 1
		fi
		if ! /bin/busybox mkfifo -m 0600 "$metadata_fetch_fifo"; then
			return 1
		fi
		(
			/bin/busybox timeout -s KILL "$IMDS_DEADLINE_SECONDS" \
				/usr/bin/wget \
				--connect-timeout="$IMDS_CONNECT_TIMEOUT_SECONDS" \
				--read-timeout="$IMDS_READ_TIMEOUT_SECONDS" \
				--max-redirect=0 \
				--no-proxy \
				--tries=1 \
				--quiet \
				--server-response \
				--output-document=- \
				"$metadata_url"
		) > "$metadata_fetch_fifo" 2> "$metadata_fetch_status_path" &
		metadata_fetch_pid=$!
		metadata_reader_status=0
		if /bin/busybox head -c "$metadata_capture_bytes" \
			< "$metadata_fetch_fifo" > "$metadata_output_path"
		then
			metadata_reader_status=0
		else
			metadata_reader_status=$?
		fi
		metadata_wget_status=0
		if wait "$metadata_fetch_pid"; then
			metadata_wget_status=0
		else
			metadata_wget_status=$?
		fi
		# wget exits 8 on any error status. Only a 404 status line from the
		# service itself says that user-data was not given.
		metadata_absent=no
		if [ "$metadata_leaf" = user-data ] &&
			[ "$metadata_wget_status" -eq 8 ] &&
			/bin/busybox awk '
				NR == 1 { absent = $1 ~ /^HTTP\/1\.[01]$/ && $2 == "404" }
				END { exit absent ? 0 : 1 }
			' "$metadata_fetch_status_path"
		then
			metadata_absent=yes
		fi
		if ! /bin/busybox rm -f -- "$metadata_fetch_fifo" \
			"$metadata_fetch_status_path"
		then
			return 1
		fi
		metadata_fetch_fifo=
		metadata_fetch_status_path=
		if [ ! -f "$metadata_output_path" ] ||
			[ -L "$metadata_output_path" ]
		then
			return 1
		fi
		metadata_response_size=$(
			/bin/busybox stat -c '%s' -- "$metadata_output_path"
		) || return 1
		if [ "$metadata_response_size" -gt "$metadata_max_bytes" ]; then
			return 2
		fi
		if [ "$metadata_absent" = yes ]; then
			return 3
		fi
		if [ "$metadata_reader_status" -eq 0 ] &&
			[ "$metadata_wget_status" -eq 0 ]
		then
			return 0
		fi
		if ! /bin/busybox rm -f -- "$metadata_output_path"; then
			return 1
		fi
		if [ "$metadata_attempt" -lt "$IMDS_ATTEMPT_LIMIT" ]; then
			/bin/busybox sleep "$IMDS_RETRY_DELAY_SECONDS" || return 1
		fi
		metadata_attempt=$((metadata_attempt + 1))
	done
	return 1
}

# install_file <path> <mode> <owner> <command>...: replaces <path> whole with the
# command's output through a synced temporary file beside it. The rename
# replaces a planted link instead of following it, and refuses a directory.
install_file() {
	install_path=$1
	install_mode=$2
	install_owner=$3
	shift 3
	# ~ajo-ops/.ssh belongs to the operator UID, so its directory may be a link.
	[ ! -L "${install_path%/*}" ] || return 1
	install_temp=$(
		/bin/busybox mktemp "${install_path%/*}/.ajo.${install_path##*/}.XXXXXX"
	) || return 1
	if "$@" > "$install_temp" &&
		/bin/busybox chown "$install_owner" "$install_temp" &&
		/bin/busybox chmod "$install_mode" "$install_temp" &&
		/bin/busybox sync "$install_temp" &&
		/bin/busybox mv -fT -- "$install_temp" "$install_path"
	then
		/bin/busybox sync "${install_path%/*}"
		return
	fi
	/bin/busybox rm -f -- "$install_temp"
	return 1
}

# Generates the host key pair under its final directory with private modes,
# publishes the public half and then renames the private half. A failure
# removes what it published, so the pair is whole or absent.
generate_host_key() {
	key_temp=/etc/ssh/.ajo.ssh_host_ed25519_key
	if ! /bin/busybox rm -f -- "$key_temp" "$key_temp.pub" ||
		! /usr/bin/ssh-keygen -q -t ed25519 -N '' -f "$key_temp" >/dev/null 2>&1 ||
		! /bin/busybox chmod 0644 "$key_temp.pub" ||
		! /bin/busybox sync "$key_temp" "$key_temp.pub" ||
		! /bin/busybox mv -fT -- "$key_temp.pub" "$host_public_path"
	then
		/bin/busybox rm -f -- "$key_temp" "$key_temp.pub"
		return 1
	fi
	if ! /bin/busybox mv -fT -- "$key_temp" "$host_key_path"; then
		/bin/busybox rm -f -- "$key_temp" "$host_public_path"
		return 1
	fi
	/bin/busybox sync /etc/ssh
}

# install_file runs the producers below.
# shellcheck disable=SC2329
write_machine_id() {
	if ! /bin/busybox hexdump -n 16 -e '16/1 "%02x"' /dev/urandom; then
		return 1
	fi
	printf '\n'
}

# shellcheck disable=SC2329
write_state() {
	printf '%s\n' \
		"schema	ajo.hostimage.state/v2" \
		"result	$1" \
		"host_key_type	ssh-ed25519" \
		"host_key_fingerprint	$host_key_fingerprint" \
		"hostname	$applied_hostname" \
		"authorized_key_count	$authorized_key_count" \
		"growth_occurred	$growth_occurred" \
		"filesystem_size_bytes	$filesystem_size_bytes" \
		"reason	$2"
}

# publish_state <result> <reason>: the public boot state the admin reads. It
# never carries the machine-id.
publish_state() {
	install_file "$state_path" 0644 0:0 write_state "$1" "$2"
}

degrade() {
	degraded_reason=$1
	if ! cleanup_metadata_work; then
		error 'cannot remove private first-boot metadata staging'
		degraded_reason=${degraded_reason}_metadata_cleanup_failed
	fi
	publish_state degraded "$degraded_reason" ||
		error "cannot publish the degraded host state: $degraded_reason"
	console_result degraded
	error "first boot degraded: $degraded_reason"
	exit 1
}

degrade_after_access() {
	publish_state degraded "$1" ||
		error "cannot publish the degraded host state: $1"
	console_result degraded
	error "first boot degraded: $1"
	# Access is already complete. Returning success lets OpenRC start sshd even
	# though the host state and console correctly report the degraded step.
	exit 0
}

if ! /bin/busybox timeout -k 5 30 /bin/busybox dd \
	if=/dev/random of=/dev/null bs=1 count=1 2>/dev/null
then
	degrade entropy_timeout
fi

if [ -e "$machine_id_path" ] || [ -L "$machine_id_path" ]; then
	if [ -L "$machine_id_path" ] || [ ! -f "$machine_id_path" ]; then
		degrade machine_id_path_invalid
	fi
fi
machine_id_preserved=no
if [ ! -s "$machine_id_path" ]; then
	if ! install_file "$machine_id_path" 0444 0:0 write_machine_id; then
		degrade machine_id_generation_failed
	fi
else
	machine_id_preserved=yes
fi
if ! validate_machine_id "$machine_id_path"; then
	degrade machine_id_invalid
fi
IFS= read -r machine_id < "$machine_id_path" ||
	degrade machine_id_read_failed
if [ "$machine_id_preserved" = yes ]; then
	printf '[ajo] machine-id preserved\n'
fi

for observed_host_key in /etc/ssh/ssh_host_*; do
	if [ ! -e "$observed_host_key" ] && [ ! -L "$observed_host_key" ]; then
		continue
	fi
	case $observed_host_key in
		"$host_key_path"|"$host_public_path") ;;
		*) degrade unexpected_host_key ;;
	esac
done
if [ -L "$host_key_path" ] || [ -L "$host_public_path" ]; then
	degrade host_key_path_invalid
fi
if [ -e "$host_key_path" ] && [ -e "$host_public_path" ]; then
	if ! validate_host_key_pair "$host_key_path" "$host_public_path"; then
		degrade host_key_invalid
	fi
elif [ ! -e "$host_key_path" ] && [ ! -e "$host_public_path" ]; then
	if ! generate_host_key; then
		degrade host_key_generation_failed
	fi
else
	degrade host_key_incomplete
fi

if ! /usr/sbin/sshd -t -f /etc/ssh/sshd_config >/dev/null 2>&1; then
	degrade sshd_validation_failed
fi
if ! /bin/busybox awk '
	/^[[:space:]]*#/ { next }
	tolower($1) == "hostkey" {
		count++
		if ($0 != "HostKey /etc/ssh/ssh_host_ed25519_key")
			invalid = 1
	}
	END { exit count == 1 && !invalid ? 0 : 1 }
' /etc/ssh/sshd_config
then
	degrade host_key_config_invalid
fi
host_key_fingerprint=$(host_fingerprint "$host_public_path") ||
	degrade host_key_fingerprint_invalid
if ! install_file "$host_keys_path" 0644 0:0 \
	printf 'ssh-ed25519 %s\n' "$host_key_fingerprint"
then
	degrade host_keys_publish_failed
fi

applied_hostname=$(/bin/busybox cat "$hostname_path") && [ -n "$applied_hostname" ] ||
	degrade existing_hostname_invalid

if ! prepare_metadata_work; then
	degrade metadata_staging_failed
fi

metadata_hostname_path=$metadata_work_dir/hostname
if fetch_metadata_leaf hostname \
	"$IMDS_HOSTNAME_MAX_BYTES" "$metadata_hostname_path"
then
	:
else
	metadata_fetch_status=$?
	if [ "$metadata_fetch_status" -eq 2 ]; then
		degrade imds_hostname_oversized
	fi
	degrade imds_hostname_fetch_exhausted
fi
if metadata_hostname=$(/bin/busybox cat "$metadata_hostname_path") &&
	valid_host "$metadata_hostname"
then
	applied_hostname=$metadata_hostname
	if ! install_file "$hostname_path" 0644 0:0 printf '%s\n' "$applied_hostname"; then
		degrade hostname_install_failed
	fi
	if ! /bin/hostname "$applied_hostname"; then
		degrade hostname_apply_failed
	fi
else
	printf '[ajo] [warning] invalid IMDS hostname; keeping hostname=%s\n' \
		"$applied_hostname"
fi

metadata_public_keys_path=$metadata_work_dir/public-keys
if fetch_metadata_leaf public-keys \
	"$IMDS_PUBLIC_KEYS_MAX_BYTES" "$metadata_public_keys_path"
then
	:
else
	metadata_fetch_status=$?
	if [ "$metadata_fetch_status" -eq 2 ]; then
		degrade imds_public_keys_oversized
	fi
	degrade imds_public_keys_fetch_exhausted
fi
metadata_public_keys_size=$(
	/bin/busybox stat -c '%s' -- "$metadata_public_keys_path"
) || degrade imds_public_keys_stat_failed
if [ "$metadata_public_keys_size" -eq 0 ]; then
	degrade imds_public_keys_empty
fi
validated_authorized_key_count=$(
	validate_authorized_keys "$metadata_public_keys_path"
) || degrade imds_public_keys_invalid
if ! install_file "$authorized_keys_path" 0600 1000:1000 \
	/bin/busybox cat "$metadata_public_keys_path"
then
	degrade authorized_keys_install_failed
fi
authorized_key_count=$validated_authorized_key_count

# Read on every boot, so the ACME authority always follows the metadata.
metadata_user_data_path=$metadata_work_dir/user-data
if fetch_metadata_leaf user-data \
	"$IMDS_USER_DATA_MAX_BYTES" "$metadata_user_data_path"
then
	:
else
	metadata_fetch_status=$?
	if [ "$metadata_fetch_status" -eq 2 ]; then
		degrade imds_user_data_oversized
	fi
	if [ "$metadata_fetch_status" -ne 3 ]; then
		degrade imds_user_data_fetch_exhausted
	fi
fi
if [ -s "$metadata_user_data_path" ]; then
	validate_user_data "$metadata_user_data_path" ||
		degrade imds_user_data_invalid
	AJO_ACME_AUTHORITY=local
	AJO_ACME_DIRECTORY=$(
		/bin/busybox awk 'NR == 1 { print $2 }' "$metadata_user_data_path"
	) || degrade imds_user_data_invalid
	if ! install_file "$acme_root_path" 0644 0:0 \
		/bin/busybox awk 'NR > 1' "$metadata_user_data_path"
	then
		degrade acme_root_install_failed
	fi
elif ! /bin/busybox rm -f -- "$acme_root_path"; then
	degrade acme_root_removal_failed
fi

if ! /usr/sbin/sshd -t -f /etc/ssh/sshd_config >/dev/null 2>&1; then
	degrade sshd_access_validation_failed
fi
if ! cleanup_metadata_work; then
	degrade metadata_cleanup_failed
fi

printf '[ajo] access-ready hostname=%s authorized_key_count=%s\n' \
	"$applied_hostname" "$authorized_key_count"
# Owner access exists from here on, so Apps can too: close IMDS to the operator
# UID before any later step can degrade the host with sshd still starting.
if ! seal_metadata_route; then
	degrade_after_access metadata_route_seal_failed
fi
if ! grow_root_filesystem; then
	degrade_after_access "$grow_failure_reason"
fi
if ! /usr/local/libexec/ajo/app-boundary initialize; then
	degrade_after_access resource_boundaries_failed
fi
if ! publish_state ready ''; then
	degrade_after_access ready_state_write_failed
fi
if ! render_ingress_site; then
	degrade_after_access ingress_site_render_failed
fi
host_ready
console_result ready
exit 0
