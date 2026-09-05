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
receipt_path=/var/lib/ajo/first-boot.receipt
state_path=/var/lib/ajo-state/host.tsv
dmi_path=/sys/class/dmi/id/sys_vendor
dmi_serial_path=/sys/class/dmi/id/product_serial
# The certificate authority is fixed by the HostImage and shared by all
# renewal paths. Changing it requires rebuilding the image.
AJO_ACME_AUTHORITY=letsencrypt
AJO_ACME_DIRECTORY=https://acme-v02.api.letsencrypt.org/directory
IMDS_BASE_URL=http://169.254.169.254/metadata/v1
IMDS_ATTEMPT_LIMIT=3
IMDS_CONNECT_TIMEOUT_SECONDS=1
IMDS_READ_TIMEOUT_SECONDS=2
IMDS_DEADLINE_SECONDS=5
IMDS_RETRY_DELAY_SECONDS=1
IMDS_ID_MAX_BYTES=21
IMDS_HOSTNAME_MAX_BYTES=64
IMDS_PUBLIC_KEYS_MAX_BYTES=16384
IMDS_PUBLIC_KEY_MAX_BYTES=4096
IMDS_PUBLIC_KEY_MAX_COUNT=16
GPT_TRAILING_SECTORS=33
machine_id=
host_key_fingerprint=
dmi_vendor=
instance_id=unavailable
applied_hostname=unavailable
authorized_key_count=0
growth_occurred=unavailable
filesystem_size_bytes=unavailable
new_private_digest=
new_public_digest=
atomic_temp=
atomic_public_temp=
metadata_work_dir=
metadata_fetch_fifo=
metadata_public_keys_path=
metadata_key_line_path=
metadata_key_fingerprint_path=
grow_work_dir=
grow_table_path=
grow_stdout_path=
grow_stderr_path=
grow_failure_reason=storage_growth_failed

error() {
	printf '[ajo] [error] %s\n' "$*" >&2
}

console_result() {
	printf '[ajo] result=%s machine_id=%s host_key_fingerprint=%s instance_id=%s hostname=%s authorized_key_count=%s\n' \
		"$1" "$machine_id" "$host_key_fingerprint" "$instance_id" \
		"$applied_hostname" "$authorized_key_count"
}

host_ready() {
	printf '[ajo] host-ready growth_occurred=%s filesystem_size_bytes=%s\n' \
		"$growth_occurred" "$filesystem_size_bytes"
}

file_digest() {
	digest_output=$(/bin/busybox sha256sum "$1") || return 1
	digest_value=${digest_output%% *}
	[ "${#digest_value}" -eq 64 ] || return 1
	case $digest_value in
		*[!0-9a-f]*) return 1 ;;
	esac
	printf '%s\n' "$digest_value"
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

read_instance_identifier() {
	identifier_path=$1
	/bin/busybox awk '
		NR == 1 {
			valid = length($0) >= 1 && length($0) <= 20 &&
				$0 !~ /[^0-9]/
			if (valid)
				printf "%s", $0
			next
		}
		{ valid = 0 }
		END { exit NR == 1 && valid ? 0 : 1 }
	' "$identifier_path"
}

read_valid_hostname() {
	validated_hostname_path=$1
	# An FQDN, not a single label. The name has to be able to be the one DNS
	# knows, because it is also the vhost's server_name and the subject of the
	# certificate: splitting them would mean a second source of truth for the
	# host's name, and the whole point of the three-leaf allowlist is that there
	# is one.
	#
	# Still narrow where it matters. Only [a-z0-9.-] survives, so nothing here
	# can close an nginx directive or open another one, and the length bounds are
	# the DNS ones rather than a guess.
	/bin/busybox awk '
		NR == 1 {
			valid = length($0) >= 1 && length($0) <= 253 &&
				$0 !~ /[^a-z0-9.-]/ &&
				$0 !~ /^[-.]/ && $0 !~ /[-.]$/ &&
				$0 !~ /\.\./ && $0 !~ /\.-/ && $0 !~ /-\./
			if (valid) {
				label_count = split($0, labels, ".")
				for (i = 1; i <= label_count; i++) {
					if (length(labels[i]) < 1 ||
						length(labels[i]) > 63)
					{
						valid = 0
						break
					}
				}
			}
			if (valid)
				printf "%s", $0
			next
		}
		{ valid = 0 }
		END { exit NR == 1 && valid ? 0 : 1 }
	' "$validated_hostname_path"
}

validate_hostname_file() {
	validated_hostname_file=$1
	validated_hostname_size=$(
		/bin/busybox stat -c '%s' -- "$validated_hostname_file"
	) || return 1
	if [ "$validated_hostname_size" -lt 1 ] ||
		[ "$validated_hostname_size" -gt "$IMDS_HOSTNAME_MAX_BYTES" ]
	then
		return 1
	fi
	read_valid_hostname "$validated_hostname_file" >/dev/null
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
	metadata_public_keys_path=
	metadata_key_line_path=
	metadata_key_fingerprint_path=
}

render_acme_authority() {
	acme_authority=$1
	acme_url=$2
	acme_target=$3
	acme_temp=$acme_target.ajo
	if ! printf '%s\n' \
		"authority $acme_authority {" \
		"	api url \"$acme_url\"" \
		"	account key \"/etc/acme/$acme_authority.pem\"" \
		"}" \
		"" \
		"domain $applied_hostname {" \
		"	domain key \"/etc/ssl/ajo/$applied_hostname.key\"" \
		"	domain full chain certificate \"/etc/ssl/ajo/$applied_hostname.pem\"" \
		"	challengedir \"/var/www/acme\"" \
		"	sign with $acme_authority" \
		"}" > "$acme_temp"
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

# Discard certificates and TLS configuration for foreign hostnames.
# Preserve this host's material and tenant names strictly beneath it.
# This does not make booted-disk cloning safe: other host identities and the
# ACME account key can still be duplicated.
discard_foreign_tls() {
	tls_site=/etc/nginx/http.d/20-tls.conf
	if [ -e "$tls_site" ] || [ -L "$tls_site" ]; then
		if [ -L "$tls_site" ] || [ ! -f "$tls_site" ]; then
			return 1
		fi
		if ! /bin/busybox grep -Fxq "	server_name $applied_hostname;" \
			"$tls_site"
		then
			/bin/busybox rm -f -- "$tls_site" || return 1
			printf '[ajo] discarded a TLS site issued to another host\n'
		fi
	fi

	# The certificate and key too, not only the block that served them. A private
	# key belonging to another host is duplication whether or not nginx offers
	# it, and leaving it would also let a later renew-cert pick it back up.
	for tls_material in /etc/ssl/ajo/*; do
		if [ ! -e "$tls_material" ] && [ ! -L "$tls_material" ]; then
			continue
		fi
		case ${tls_material##*/} in
			"$applied_hostname.pem" | "$applied_hostname.key" | \
			*".$applied_hostname.pem" | *".$applied_hostname.key") continue ;;
		esac
		/bin/busybox rm -rf -- "$tls_material" || return 1
		printf '[ajo] discarded TLS material for another host\n'
	done
}

render_ingress_site() {
	# Render the metadata-selected hostname and its public ACME challenge path.
	# An absent App returns 503; unknown hosts remain rejected by the default vhost.
	case $applied_hostname in
		'' | unavailable) return 1 ;;
		*[!a-z0-9.-]* | -* | *- | .* | *.) return 1 ;;
	esac

	ingress_site_temp=/etc/nginx/http.d/10-host.conf.ajo
	if ! printf '%s\n' \
		"server {" \
		"	listen 80;" \
		"	listen [::]:80;" \
		"	server_name $applied_hostname;" \
		"	limit_conn ajo_per_ip 32;" \
		"	location /.well-known/acme-challenge/ {" \
		"		alias /var/www/acme/;" \
		"	}" \
		"	location / {" \
		"		proxy_pass http://127.0.0.1:8080;" \
		"		proxy_http_version 1.1;" \
		"		proxy_buffering off;" \
		"		proxy_set_header Host \$host;" \
		"		proxy_set_header X-Forwarded-For \$remote_addr;" \
		"		proxy_set_header X-Forwarded-Proto \$scheme;" \
		"		proxy_connect_timeout 5s;" \
		"		proxy_read_timeout 30s;" \
		"		proxy_intercept_errors on;" \
		"		error_page 502 504 = @absent;" \
		"	}" \
		"	location @absent {" \
		"		return 503;" \
		"	}" \
		"}" > "$ingress_site_temp"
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
	# One file, one authority, baked at build time. Rendering two and letting a
	# flag choose is what put an unexercised production path on a nightly timer.
	render_acme_authority "$AJO_ACME_AUTHORITY" "$AJO_ACME_DIRECTORY" \
		/etc/acme-client.conf || return 1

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

prepare_grow_work() {
	grow_work_dir=$(
		/bin/busybox mktemp -d /tmp/ajo-grow.XXXXXX
	) || return 1
	case $grow_work_dir in
		/tmp/ajo-grow.??????) ;;
		*) return 1 ;;
	esac
	grow_work_state=$(
		/bin/busybox stat -c '%u:%g:%a:%F' -- "$grow_work_dir"
	) || return 1
	[ "$grow_work_state" = '0:0:700:directory' ] || return 1
	grow_table_path=$grow_work_dir/partition-table
	grow_stdout_path=$grow_work_dir/stdout
	grow_stderr_path=$grow_work_dir/stderr
}

cleanup_grow_work() {
	[ -n "$grow_work_dir" ] || return 0
	case $grow_work_dir in
		/tmp/ajo-grow.??????) ;;
		*) return 1 ;;
	esac
	if [ ! -d "$grow_work_dir" ] || [ -L "$grow_work_dir" ]; then
		return 1
	fi
	if ! /bin/busybox rm -rf -- "$grow_work_dir"; then
		return 1
	fi
	[ ! -e "$grow_work_dir" ] || return 1
	grow_work_dir=
	grow_table_path=
	grow_stdout_path=
	grow_stderr_path=
}

replay_grow_diagnostics() {
	diagnostic_context=$1
	diagnostic_path=$2
	if [ ! -f "$diagnostic_path" ] || [ -L "$diagnostic_path" ]; then
		error "$diagnostic_context produced no readable diagnostic"
		return
	fi
	while IFS= read -r diagnostic_line || [ -n "$diagnostic_line" ]; do
		error "$diagnostic_context: $diagnostic_line"
	done < "$diagnostic_path"
}

read_uint_file() {
	uint_path=$1
	/bin/busybox awk '
		NR == 1 && $0 ~ /^[0-9]+$/ {
			print
			valid = 1
			next
		}
		{ valid = 0 }
		END { exit NR == 1 && valid ? 0 : 1 }
	' "$uint_path"
}

detect_root_storage() {
	root_mount_fields=$(
		/bin/busybox awk '
			$5 == "/" {
				root_count++
				separator = 0
				for (field = 6; field <= NF; field++) {
					if ($field == "-") {
						separator = field
						break
					}
				}
				if (separator &&
				    $(separator + 1) == "ext4" &&
				    $(separator + 2) ~ /^\/dev\/[^[:space:]]+$/) {
					print $3 "|" $(separator + 2)
					valid = 1
				}
			}
			END { exit root_count == 1 && valid ? 0 : 1 }
		' /proc/self/mountinfo
	) || return 1
	IFS='|' read -r root_mount_device root_mount_source <<EOF
$root_mount_fields
EOF
	root_partition=$(
		/bin/busybox readlink -f "$root_mount_source"
	) || return 1
	case $root_partition in
		/dev/*) ;;
		*) return 1 ;;
	esac
	[ -b "$root_partition" ] || return 1
	root_partition_name=${root_partition##*/}
	root_partition_class=/sys/class/block/$root_partition_name
	root_partition_sysfs=$(
		/bin/busybox readlink -f "$root_partition_class"
	) || return 1
	[ -r "$root_partition_class/dev" ] &&
		[ -r "$root_partition_class/partition" ] &&
		[ -r "$root_partition_class/size" ] || return 1
	partition_mount_device=$(
		/bin/busybox awk '
			NR == 1 && $0 ~ /^[0-9]+:[0-9]+$/ {
				printf "%s", $0
				valid = 1
			}
			END { exit NR == 1 && valid ? 0 : 1 }
		' "$root_partition_class/dev"
	) || return 1
	[ "$partition_mount_device" = "$root_mount_device" ] || return 1
	root_partition_number=$(
		read_uint_file "$root_partition_class/partition"
	) || return 1
	[ "$root_partition_number" -eq 1 ] || return 1

	root_device_sysfs=${root_partition_sysfs%/*}
	[ "$root_device_sysfs" != "$root_partition_sysfs" ] || return 1
	root_device_name=${root_device_sysfs##*/}
	root_device_class=/sys/class/block/$root_device_name
	observed_device_sysfs=$(
		/bin/busybox readlink -f "$root_device_class"
	) || return 1
	[ "$observed_device_sysfs" = "$root_device_sysfs" ] || return 1
	root_device=/dev/$root_device_name
	[ -b "$root_device" ] || return 1
	[ -r "$root_device_class/size" ] || return 1
	device_size_sectors=$(
		read_uint_file "$root_device_class/size"
	) || return 1
	[ "$device_size_sectors" -gt 0 ] || return 1
}

read_partition_table() {
	: > "$grow_stderr_path" || return 1
	if /sbin/sfdisk --dump "$root_device" \
		> "$grow_table_path" 2> "$grow_stderr_path"
	then
		:
	else
		replay_grow_diagnostics 'sfdisk read' "$grow_stderr_path"
		return 1
	fi
	table_fields=$(
		/bin/busybox awk -v root="$root_partition" '
			function named_value(record, name,    marker, position, value) {
				marker = name "="
				position = index(record, marker)
				if (!position)
					return ""
				value = substr(record, position + length(marker))
				sub(/,.*/, "", value)
				gsub(/[[:space:]]/, "", value)
				return value
			}
			$1 == "label:" {
				label = $2
				label_count++
				next
			}
			$1 == "label-id:" {
				label_id = $2
				label_id_count++
				next
			}
			$1 == "first-lba:" {
				first_lba = $2
				first_count++
				next
			}
			$1 == "last-lba:" {
				last_lba = $2
				last_count++
				next
			}
			$1 == "sector-size:" {
				sector_size = $2
				sector_count++
				next
			}
			$2 == ":" && $1 ~ /^\/dev\// {
				partition_count++
				if ($1 != root)
					invalid = 1
				start = named_value($0, "start")
				size = named_value($0, "size")
				type = toupper(named_value($0, "type"))
				uuid = named_value($0, "uuid")
			}
			END {
				if (label != "gpt" ||
				    label_count != 1 || label_id_count != 1 ||
				    first_count != 1 || last_count != 1 ||
				    sector_count != 1 || partition_count != 1 ||
				    first_lba !~ /^[0-9]+$/ ||
				    last_lba !~ /^[0-9]+$/ ||
				    sector_size !~ /^[0-9]+$/ ||
				    start !~ /^[0-9]+$/ || size !~ /^[0-9]+$/ ||
				    type != \
				    "0FC63DAF-8483-4772-8E79-3D69D8477DE4")
					invalid = 1
				if (!invalid)
					print label_id "|" first_lba "|" last_lba "|" \
						sector_size "|" start "|" size "|" uuid "|" type
				exit invalid ? 1 : 0
			}
		' "$grow_table_path"
	) || return 1
	IFS='|' read -r table_disk_uuid table_first_lba table_last_lba \
		table_sector_size table_partition_start table_partition_size \
		table_partition_uuid table_partition_type <<EOF
$table_fields
EOF
	if [ "$table_first_lba" -ne 2048 ] ||
		[ "$table_sector_size" -ne 512 ] ||
		[ "$table_partition_start" -ne 2048 ] ||
		[ "$table_partition_size" -le 0 ]
	then
		return 1
	fi
	table_partition_end=$(
		/bin/busybox awk \
			-v start="$table_partition_start" \
			-v size="$table_partition_size" '
			BEGIN {
				end = start + size - 1
				if (end < start || end != int(end))
					exit 1
				printf "%.0f\n", end
			}
		'
	) || return 1
	if [ "$table_partition_end" -gt "$table_last_lba" ]; then
		return 1
	fi
}

verify_partition_boot_contract() {
	: > "$grow_stderr_path" || return 1
	if partition_label=$(
		/sbin/sfdisk --part-label "$root_device" 1 \
			2> "$grow_stderr_path"
	); then
		:
	else
		replay_grow_diagnostics \
			'sfdisk partition-name read' "$grow_stderr_path"
		grow_failure_reason=root_partition_name_read_failed
		return 1
	fi
	if [ "$partition_label" != root ]; then
		grow_failure_reason=root_partition_name_invalid
		return 1
	fi
	: > "$grow_stderr_path" || return 1
	if partition_attributes=$(
		/sbin/sfdisk --part-attrs "$root_device" 1 \
			2> "$grow_stderr_path"
	); then
		:
	else
		replay_grow_diagnostics \
			'sfdisk partition-attributes read' "$grow_stderr_path"
		grow_failure_reason=root_partition_attributes_read_failed
		return 1
	fi
	if [ "$partition_attributes" != LegacyBIOSBootable ]; then
		grow_failure_reason=root_partition_boot_attribute_invalid
		return 1
	fi
}

partition_fills_label() {
	partition_tail_sectors=$((table_last_lba - table_partition_end))
	[ "$partition_tail_sectors" -ge 0 ] &&
		[ "$partition_tail_sectors" -lt "$table_first_lba" ]
}

read_filesystem_geometry() {
	: > "$grow_stderr_path" || return 1
	if /usr/sbin/dumpe2fs -h "$root_partition" \
		> "$grow_stdout_path" 2> "$grow_stderr_path"
	then
		:
	else
		replay_grow_diagnostics 'dumpe2fs' "$grow_stderr_path"
		return 1
	fi
	filesystem_fields=$(
		/bin/busybox awk -F ':' '
			$1 == "Block count" {
				value = $2
				gsub(/[[:space:]]/, "", value)
				block_count = value
				block_count_rows++
			}
			$1 == "Block size" {
				value = $2
				gsub(/[[:space:]]/, "", value)
				block_size = value
				block_size_rows++
			}
			END {
				if (block_count_rows != 1 || block_size_rows != 1 ||
				    block_count !~ /^[0-9]+$/ ||
				    block_size !~ /^[0-9]+$/ ||
				    block_count == 0 || block_size == 0)
					exit 1
				print block_count "|" block_size
			}
		' "$grow_stdout_path"
	) || return 1
	IFS='|' read -r filesystem_blocks filesystem_block_size <<EOF
$filesystem_fields
EOF
	filesystem_bytes=$(
		/bin/busybox awk \
			-v blocks="$filesystem_blocks" \
			-v block_size="$filesystem_block_size" '
			BEGIN {
				bytes = blocks * block_size
				if (bytes <= 0 || bytes != int(bytes))
					exit 1
				printf "%.0f\n", bytes
			}
		'
	) || return 1
}

verify_root_quota_features() {
	: > "$grow_stderr_path" || return 1
	if /usr/sbin/dumpe2fs -h "$root_partition" \
		> "$grow_stdout_path" 2> "$grow_stderr_path"
	then
		:
	else
		replay_grow_diagnostics 'dumpe2fs quota features' "$grow_stderr_path"
		return 1
	fi
	/bin/busybox awk -F ':' '
		$1 == "Filesystem features" {
			for (field = 2; field <= NF; field++) {
				count = split($field, features, /[[:space:]]+/)
				for (feature_index = 1; feature_index <= count; feature_index++) {
					if (features[feature_index] == "quota") quota++
					if (features[feature_index] == "project") project++
				}
			}
			rows++
		}
		END { exit rows == 1 && quota == 1 && project == 1 ? 0 : 1 }
	' "$grow_stdout_path"
}

verify_partition_filesystem_size() {
	partition_bytes=$(
		/bin/busybox awk \
			-v sectors="$table_partition_size" '
			BEGIN {
				bytes = sectors * 512
				if (bytes <= 0 || bytes != int(bytes))
					exit 1
				printf "%.0f\n", bytes
			}
		'
	) || return 1
	# A partition is a whole number of 512-byte sectors, which is rarely a whole
	# number of filesystem blocks, so the filesystem can never match it exactly.
	# Observed: an 8 GiB grow leaves a 16775135-sector partition, 3584 bytes
	# short of a 4 KiB boundary. Require that it fills the partition to within
	# one block, and never exceeds it.
	if [ "$filesystem_bytes" -gt "$partition_bytes" ]; then
		return 1
	fi
	unused_bytes=$((partition_bytes - filesystem_bytes))
	[ "$unused_bytes" -lt "$filesystem_block_size" ]
}

verify_partition_identity_preserved() {
	[ "$table_disk_uuid" = "$original_disk_uuid" ] &&
		[ "$table_partition_uuid" = "$original_partition_uuid" ] &&
		[ "$table_partition_type" = "$original_partition_type" ] &&
		[ "$table_partition_start" -eq "$original_partition_start" ]
}

grow_root_filesystem() {
	grow_failure_reason=storage_growth_failed
	growth_occurred=unavailable
	filesystem_size_bytes=unavailable
	if ! prepare_grow_work; then
		grow_failure_reason=storage_staging_failed
		return 1
	fi
	if ! detect_root_storage; then
		grow_failure_reason=root_storage_detection_failed
		return 1
	fi
	if ! read_partition_table; then
		grow_failure_reason=root_partition_table_invalid
		return 1
	fi
	if ! verify_partition_boot_contract; then
		return 1
	fi

	original_disk_uuid=$table_disk_uuid
	original_partition_uuid=$table_partition_uuid
	original_partition_type=$table_partition_type
	original_partition_start=$table_partition_start
	original_partition_size=$table_partition_size
	label_device_last_lba=$((table_last_lba + GPT_TRAILING_SECTORS))
	device_last_lba=$((device_size_sectors - 1))
	if [ "$device_last_lba" -lt "$label_device_last_lba" ]; then
		grow_failure_reason=gpt_exceeds_root_device
		return 1
	fi

	if ! read_filesystem_geometry; then
		grow_failure_reason=root_filesystem_geometry_invalid
		return 1
	fi
	if ! verify_root_quota_features; then
		grow_failure_reason=root_filesystem_quota_features_invalid
		return 1
	fi
	filesystem_blocks_before=$filesystem_blocks
	filesystem_block_size_before=$filesystem_block_size
	filesystem_bytes_before=$filesystem_bytes

	partition_table_changed=no
	if [ "$device_last_lba" -gt "$label_device_last_lba" ]; then
		: > "$grow_stdout_path" || return 1
		if /sbin/sfdisk --lock=yes --no-reread --no-tell-kernel \
			--relocate gpt-bak-std "$root_device" \
			> "$grow_stdout_path" 2>&1
		then
			:
		else
			replay_grow_diagnostics \
				'sfdisk GPT relocation' "$grow_stdout_path"
			grow_failure_reason=gpt_backup_relocation_failed
			return 1
		fi
		if ! read_partition_table; then
			grow_failure_reason=relocated_gpt_invalid
			return 1
		fi
		if ! verify_partition_identity_preserved; then
			grow_failure_reason=gpt_relocation_changed_partition
			return 1
		fi
		if ! verify_partition_boot_contract; then
			return 1
		fi
		label_device_last_lba=$((table_last_lba + GPT_TRAILING_SECTORS))
		if [ "$device_last_lba" -ne "$label_device_last_lba" ]; then
			grow_failure_reason=gpt_backup_relocation_unverified
			return 1
		fi
	fi

	if ! partition_fills_label; then
		: > "$grow_stdout_path" || return 1
		if printf ', +\n' |
			/sbin/sfdisk --lock=yes --no-reread --no-tell-kernel \
				-N 1 "$root_device" \
				> "$grow_stdout_path" 2>&1
		then
			:
		else
			replay_grow_diagnostics \
				'sfdisk root-partition resize' "$grow_stdout_path"
			grow_failure_reason=root_partition_resize_failed
			return 1
		fi
		partition_table_changed=yes
		if ! read_partition_table; then
			grow_failure_reason=resized_root_partition_table_invalid
			return 1
		fi
		if ! verify_partition_identity_preserved; then
			grow_failure_reason=root_partition_identity_changed
			return 1
		fi
		if [ "$table_partition_size" -le "$original_partition_size" ]; then
			grow_failure_reason=root_partition_did_not_grow
			return 1
		fi
		if ! partition_fills_label; then
			grow_failure_reason=root_partition_does_not_fill_device
			return 1
		fi
		if ! verify_partition_boot_contract; then
			return 1
		fi
		: > "$grow_stdout_path" || return 1
		if /sbin/sfdisk --verify "$root_device" \
			> "$grow_stdout_path" 2>&1
		then
			:
		else
			replay_grow_diagnostics \
				'sfdisk root-partition verification' "$grow_stdout_path"
			grow_failure_reason=root_partition_verification_failed
			return 1
		fi
	fi

	if [ "$partition_table_changed" = yes ]; then
		: > "$grow_stdout_path" || return 1
		if /usr/sbin/partx --update --nr 1 "$root_device" \
			> "$grow_stdout_path" 2>&1
		then
			:
		else
			replay_grow_diagnostics \
				'partx root-partition update' "$grow_stdout_path"
			grow_failure_reason=root_partition_reread_failed
			return 1
		fi
	fi
	kernel_partition_size=$(
		read_uint_file "$root_partition_class/size"
	) || {
		grow_failure_reason=kernel_partition_size_read_failed
		return 1
	}
	if [ "$kernel_partition_size" -ne "$table_partition_size" ]; then
		grow_failure_reason=kernel_partition_size_stale
		return 1
	fi

	if verify_partition_filesystem_size; then
		growth_occurred=no
		filesystem_size_bytes=$filesystem_bytes
	elif [ "$filesystem_bytes" -lt "$partition_bytes" ]; then
		filesystem_size_bytes=unavailable
		: > "$grow_stdout_path" || return 1
		if /usr/sbin/resize2fs "$root_partition" \
			> "$grow_stdout_path" 2>&1
		then
			:
		else
			replay_grow_diagnostics 'resize2fs' "$grow_stdout_path"
			grow_failure_reason=root_filesystem_resize_failed
			return 1
		fi
		if ! read_filesystem_geometry; then
			grow_failure_reason=resized_root_filesystem_geometry_invalid
			return 1
		fi
		if [ "$filesystem_block_size" -ne "$filesystem_block_size_before" ]; then
			grow_failure_reason=root_filesystem_block_size_changed
			return 1
		fi
		if [ "$filesystem_blocks" -le "$filesystem_blocks_before" ]; then
			grow_failure_reason=root_filesystem_did_not_grow
			return 1
		fi
		if ! verify_partition_filesystem_size; then
			grow_failure_reason=root_filesystem_does_not_fill_partition
			return 1
		fi
		growth_occurred=yes
		filesystem_size_bytes=$filesystem_bytes
	else
		grow_failure_reason=root_filesystem_exceeds_partition
		return 1
	fi
	if ! verify_root_quota_features; then
		grow_failure_reason=resized_root_filesystem_quota_features_invalid
		return 1
	fi

	if [ "$growth_occurred" = no ]; then
		if [ "$partition_table_changed" != no ] ||
			[ "$filesystem_bytes" -ne "$filesystem_bytes_before" ]
		then
			grow_failure_reason=storage_noop_unverified
			return 1
		fi
	fi
	if ! cleanup_grow_work; then
		grow_failure_reason=storage_cleanup_failed
		return 1
	fi
}

fetch_metadata_leaf() {
	metadata_leaf=$1
	metadata_max_bytes=$2
	metadata_output_path=$3
	case $metadata_leaf in
		id|hostname|public-keys) ;;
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
		if [ -e "$metadata_fetch_fifo" ] ||
			[ -L "$metadata_fetch_fifo" ] ||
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
				--output-document=- \
				"$metadata_url"
		) > "$metadata_fetch_fifo" 2>/dev/null &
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
		if ! /bin/busybox rm -f -- "$metadata_fetch_fifo"; then
			return 1
		fi
		metadata_fetch_fifo=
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

write_machine_id() {
	if ! /bin/busybox hexdump -n 16 -e '16/1 "%02x"' /dev/urandom; then
		return 1
	fi
	printf '\n'
}

write_receipt_content() {
	printf '%s\n' \
		"schema	ajo.firstboot.receipt/v3" \
		"result	$receipt_result" \
		"machine_id	$machine_id" \
		"host_key_type	ssh-ed25519" \
		"host_key_fingerprint	$host_key_fingerprint" \
		"dmi_vendor	$dmi_vendor" \
		"instance_id	$instance_id" \
		"hostname	$applied_hostname" \
		"authorized_key_count	$authorized_key_count" \
		"growth_occurred	$growth_occurred" \
		"filesystem_size_bytes	$filesystem_size_bytes" \
		"reason	$receipt_reason"
}

write_state_content() {
	printf '%s\n' \
		"schema	ajo.hostimage.state/v1" \
		"result	$receipt_result" \
		"host_key_type	ssh-ed25519" \
		"host_key_fingerprint	$host_key_fingerprint" \
		"dmi_vendor	$dmi_vendor" \
		"hostname	$applied_hostname" \
		"authorized_key_count	$authorized_key_count" \
		"growth_occurred	$growth_occurred" \
		"filesystem_size_bytes	$filesystem_size_bytes" \
		"reason	$receipt_reason"
}

validate_receipt() {
	validated_receipt_path=$1
	if [ ! -f "$validated_receipt_path" ] ||
		[ -L "$validated_receipt_path" ]
	then
		return 1
	fi
	/bin/busybox awk -F '	' \
		-v result="$receipt_result" \
		-v machine="$machine_id" \
		-v fingerprint="$host_key_fingerprint" \
		-v vendor="$dmi_vendor" \
		-v instance="$instance_id" \
		-v hostname="$applied_hostname" \
		-v key_count="$authorized_key_count" \
		-v growth="$growth_occurred" \
		-v filesystem_size="$filesystem_size_bytes" \
		-v reason="$receipt_reason" '
		NR == 1 { valid = $0 == "schema\tajo.firstboot.receipt/v3" }
		NR == 2 { valid = valid && $1 == "result" && $2 == result && NF == 2 }
		NR == 3 { valid = valid && $1 == "machine_id" && $2 == machine && NF == 2 }
		NR == 4 { valid = valid && $0 == "host_key_type\tssh-ed25519" }
		NR == 5 {
			valid = valid && $1 == "host_key_fingerprint" &&
				$2 == fingerprint && NF == 2
		}
		NR == 6 { valid = valid && $1 == "dmi_vendor" && $2 == vendor && NF == 2 }
		NR == 7 {
			valid = valid && $1 == "instance_id" &&
				$2 == instance && NF == 2
		}
		NR == 8 { valid = valid && $1 == "hostname" && $2 == hostname && NF == 2 }
		NR == 9 {
			valid = valid && $1 == "authorized_key_count" &&
				$2 == key_count && NF == 2
		}
		NR == 10 {
			valid = valid && $1 == "growth_occurred" &&
				$2 == growth && NF == 2 &&
				(growth == "yes" || growth == "no" ||
				growth == "unavailable")
		}
		NR == 11 {
			valid = valid && $1 == "filesystem_size_bytes" &&
				$2 == filesystem_size && NF == 2 &&
				(filesystem_size == "unavailable" ||
				filesystem_size ~ /^[1-9][0-9]*$/)
		}
		NR == 12 { valid = valid && $1 == "reason" && $2 == reason && NF == 2 }
		END {
			if (result == "ready" &&
			    (growth == "unavailable" ||
			    filesystem_size == "unavailable"))
				valid = 0
			exit NR == 12 && valid ? 0 : 1
		}
	' "$validated_receipt_path"
}

validate_state() {
	validated_state_path=$1
	if [ ! -f "$validated_state_path" ] ||
		[ -L "$validated_state_path" ]
	then
		return 1
	fi
	/bin/busybox awk -F '	' \
		-v result="$receipt_result" \
		-v fingerprint="$host_key_fingerprint" \
		-v vendor="$dmi_vendor" \
		-v hostname="$applied_hostname" \
		-v key_count="$authorized_key_count" \
		-v growth="$growth_occurred" \
		-v filesystem_size="$filesystem_size_bytes" \
		-v reason="$receipt_reason" '
		NR == 1 {
			valid = $1 == "schema" &&
				$2 == "ajo.hostimage.state/v1" && NF == 2
		}
		NR == 2 { valid = valid && $1 == "result" && $2 == result && NF == 2 }
		NR == 3 {
			valid = valid && $1 == "host_key_type" &&
				$2 == "ssh-ed25519" && NF == 2
		}
		NR == 4 {
			valid = valid && $1 == "host_key_fingerprint" &&
				$2 == fingerprint && NF == 2
		}
		NR == 5 { valid = valid && $1 == "dmi_vendor" && $2 == vendor && NF == 2 }
		NR == 6 { valid = valid && $1 == "hostname" && $2 == hostname && NF == 2 }
		NR == 7 {
			valid = valid && $1 == "authorized_key_count" &&
				$2 == key_count && NF == 2
		}
		NR == 8 {
			valid = valid && $1 == "growth_occurred" &&
				$2 == growth && NF == 2 &&
				(growth == "yes" || growth == "no" ||
				growth == "unavailable")
		}
		NR == 9 {
			valid = valid && $1 == "filesystem_size_bytes" &&
				$2 == filesystem_size && NF == 2 &&
				(filesystem_size == "unavailable" ||
				filesystem_size ~ /^[1-9][0-9]*$/)
		}
		NR == 10 { valid = valid && $1 == "reason" && $2 == reason && NF == 2 }
		END {
			if (result == "ready" &&
			    (growth == "unavailable" ||
			    filesystem_size == "unavailable"))
				valid = 0
			exit NR == 10 && valid ? 0 : 1
		}
	' "$validated_state_path"
}

discard_atomic_temps() {
	discard_status=0
	for discard_path in "$atomic_public_temp" "$atomic_temp"; do
		[ -n "$discard_path" ] || continue
		if [ -e "$discard_path" ] || [ -L "$discard_path" ]; then
			if ! /bin/busybox rm -f -- "$discard_path"; then
				discard_status=1
			fi
			if [ -e "$discard_path" ] || [ -L "$discard_path" ]; then
				discard_status=1
			fi
		fi
	done
	[ "$discard_status" -eq 0 ]
}

remove_new_host_key() {
	remove_status=0
	if [ -e "$host_key_path" ] || [ -L "$host_key_path" ]; then
		if [ -L "$host_key_path" ] || [ ! -f "$host_key_path" ]; then
			return 1
		fi
		remove_digest=$(file_digest "$host_key_path") || return 1
		[ -n "$new_private_digest" ] || return 1
		[ "$remove_digest" = "$new_private_digest" ] || return 1
		if ! /bin/busybox rm -f -- "$host_key_path"; then
			return 1
		fi
		if [ -e "$host_key_path" ] || [ -L "$host_key_path" ]; then
			return 1
		fi
	fi
	if [ -e "$host_public_path" ] || [ -L "$host_public_path" ]; then
		if [ -L "$host_public_path" ] || [ ! -f "$host_public_path" ]; then
			return 1
		fi
		remove_digest=$(file_digest "$host_public_path") || return 1
		[ -n "$new_public_digest" ] || return 1
		[ "$remove_digest" = "$new_public_digest" ] || return 1
		if ! /bin/busybox rm -f -- "$host_public_path"; then
			remove_status=1
		fi
		if [ -e "$host_public_path" ] || [ -L "$host_public_path" ]; then
			remove_status=1
		fi
	fi
	if ! /bin/busybox sync /etc/ssh; then
		remove_status=1
	fi
	[ "$remove_status" -eq 0 ]
}

atomic_write() {
	atomic_kind=$1
	atomic_temp=
	atomic_public_temp=
	case $atomic_kind in
		machine_id)
			atomic_target=$machine_id_path
			atomic_parent=/etc
			atomic_mode=0444
			atomic_owner=0:0
			atomic_parent_state='0:0:755:directory'
			;;
		host_key)
			atomic_target=$host_key_path
			atomic_parent=/etc/ssh
			atomic_mode=0600
			atomic_owner=0:0
			atomic_parent_state='0:0:755:directory'
			;;
		hostname)
			atomic_target=$hostname_path
			atomic_parent=/etc
			atomic_mode=0644
			atomic_owner=0:0
			atomic_parent_state='0:0:755:directory'
			;;
		authorized_keys)
			atomic_target=$authorized_keys_path
			atomic_parent=/home/ajo-ops/.ssh
			atomic_mode=0600
			atomic_owner=1000:1000
			atomic_parent_state='1000:1000:700:directory'
			;;
		receipt)
			atomic_target=$receipt_path
			atomic_parent=/var/lib/ajo
			atomic_mode=0600
			atomic_owner=0:0
			atomic_parent_state='0:0:700:directory'
			;;
		state)
			atomic_target=$state_path
			atomic_parent=/var/lib/ajo-state
			atomic_mode=0644
			atomic_owner=0:0
			atomic_parent_state='0:0:755:directory'
			;;
		*) return 1 ;;
	esac
	if [ ! -d "$atomic_parent" ] || [ -L "$atomic_parent" ]; then
		return 1
	fi
	observed_parent_state=$(
		/bin/busybox stat -c '%u:%g:%a:%F' -- "$atomic_parent"
	) || return 1
	[ "$observed_parent_state" = "$atomic_parent_state" ] || return 1
	[ ! -L "$atomic_target" ] || return 1
	if [ -e "$atomic_target" ] && [ ! -f "$atomic_target" ]; then
		return 1
	fi
	if [ "$atomic_kind" = host_key ]; then
		[ ! -L "$host_public_path" ] || return 1
		if [ -e "$atomic_target" ] || [ -e "$host_public_path" ]; then
			return 1
		fi
	fi
	atomic_temp=$(
		/bin/busybox mktemp "$atomic_parent/.ajo.${atomic_target##*/}.XXXXXX"
	) || return 1
	if [ ! -f "$atomic_temp" ] || [ -L "$atomic_temp" ]; then
		discard_atomic_temps
		return 1
	fi
	atomic_parent_device=$(
		/bin/busybox stat -c '%d' -- "$atomic_parent"
	) || {
		discard_atomic_temps
		return 1
	}
	atomic_temp_device=$(
		/bin/busybox stat -c '%d' -- "$atomic_temp"
	) || {
		discard_atomic_temps
		return 1
	}
	[ "$atomic_parent_device" = "$atomic_temp_device" ] || {
		discard_atomic_temps
		return 1
	}

	if [ "$atomic_kind" = host_key ]; then
		if ! /bin/busybox rm -f -- "$atomic_temp"; then
			discard_atomic_temps
			return 1
		fi
		[ ! -e "$atomic_temp" ] || return 1
		if ! /usr/bin/ssh-keygen -q -t ed25519 -N '' \
			-f "$atomic_temp" >/dev/null 2>&1
		then
			discard_atomic_temps
			return 1
		fi
		atomic_public_temp=$atomic_temp.pub
		if [ ! -f "$atomic_temp" ] || [ -L "$atomic_temp" ] ||
			[ ! -f "$atomic_public_temp" ] || [ -L "$atomic_public_temp" ]
		then
			discard_atomic_temps
			return 1
		fi
		atomic_public_device=$(
			/bin/busybox stat -c '%d' -- "$atomic_public_temp"
		) || {
			discard_atomic_temps
			return 1
		}
		[ "$atomic_parent_device" = "$atomic_public_device" ] || {
			discard_atomic_temps
			return 1
		}
		if ! /bin/busybox chown 0:0 "$atomic_temp" "$atomic_public_temp" ||
			! /bin/busybox chmod 0600 "$atomic_temp" ||
			! /bin/busybox chmod 0644 "$atomic_public_temp"
		then
			discard_atomic_temps
			return 1
		fi
		if ! validate_host_key_pair "$atomic_temp" "$atomic_public_temp"; then
			discard_atomic_temps
			return 1
		fi
		new_private_digest=$(file_digest "$atomic_temp") || {
			discard_atomic_temps
			return 1
		}
		new_public_digest=$(file_digest "$atomic_public_temp") || {
			discard_atomic_temps
			return 1
		}
		if ! /bin/busybox sync "$atomic_temp" "$atomic_public_temp"; then
			discard_atomic_temps
			return 1
		fi
		if ! /bin/busybox mv -f -- "$atomic_public_temp" "$host_public_path"; then
			discard_atomic_temps
			return 1
		fi
		atomic_public_temp=
		published_public_digest=$(file_digest "$host_public_path") || {
			remove_new_host_key
			discard_atomic_temps
			return 1
		}
		[ "$published_public_digest" = "$new_public_digest" ] || {
			remove_new_host_key
			discard_atomic_temps
			return 1
		}
		published_public_state=$(
			/bin/busybox stat -c '%u:%g:%a:%F' -- "$host_public_path"
		) || {
			remove_new_host_key
			discard_atomic_temps
			return 1
		}
		[ "$published_public_state" = '0:0:644:regular file' ] || {
			remove_new_host_key
			discard_atomic_temps
			return 1
		}
		if ! /bin/busybox sync "$atomic_parent"; then
			remove_new_host_key
			discard_atomic_temps
			return 1
		fi
		if ! /bin/busybox mv -f -- "$atomic_temp" "$host_key_path"; then
			remove_new_host_key
			discard_atomic_temps
			return 1
		fi
		atomic_temp=
		if ! /bin/busybox sync "$atomic_parent"; then
			remove_new_host_key
			return 1
		fi
		if ! validate_host_key_pair "$host_key_path" "$host_public_path"; then
			remove_new_host_key
			return 1
		fi
		published_private_digest=$(file_digest "$host_key_path") || {
			remove_new_host_key
			return 1
		}
		published_public_digest=$(file_digest "$host_public_path") || {
			remove_new_host_key
			return 1
		}
		if [ "$published_private_digest" != "$new_private_digest" ] ||
			[ "$published_public_digest" != "$new_public_digest" ]
		then
			remove_new_host_key
			return 1
		fi
		return 0
	fi

	case $atomic_kind in
		machine_id)
			if ! write_machine_id > "$atomic_temp"; then
				discard_atomic_temps
				return 1
			fi
			;;
		hostname)
			if ! printf '%s\n' "$applied_hostname" > "$atomic_temp"; then
				discard_atomic_temps
				return 1
			fi
			;;
		authorized_keys)
			if ! /bin/busybox cat "$metadata_public_keys_path" \
				> "$atomic_temp"
			then
				discard_atomic_temps
				return 1
			fi
			;;
		receipt)
			if ! write_receipt_content > "$atomic_temp"; then
				discard_atomic_temps
				return 1
			fi
			;;
		state)
			if ! write_state_content > "$atomic_temp"; then
				discard_atomic_temps
				return 1
			fi
			;;
	esac
	atomic_digest=$(file_digest "$atomic_temp") || {
		discard_atomic_temps
		return 1
	}
	if ! /bin/busybox chown "$atomic_owner" "$atomic_temp" ||
		! /bin/busybox chmod "$atomic_mode" "$atomic_temp"
	then
		discard_atomic_temps
		return 1
	fi
	atomic_state=$(
		/bin/busybox stat -c '%u:%g:%a:%F' -- "$atomic_temp"
	) || {
		discard_atomic_temps
		return 1
	}
	[ "$atomic_state" = "$atomic_owner:${atomic_mode#0}:regular file" ] || {
		discard_atomic_temps
		return 1
	}
	case $atomic_kind in
		machine_id)
			validate_machine_id "$atomic_temp" || {
				discard_atomic_temps
				return 1
			}
			;;
		hostname)
			validate_hostname_file "$atomic_temp" || {
				discard_atomic_temps
				return 1
			}
			;;
		authorized_keys)
			validate_authorized_keys "$atomic_temp" >/dev/null || {
				discard_atomic_temps
				return 1
			}
			;;
		receipt)
			validate_receipt "$atomic_temp" || {
				discard_atomic_temps
				return 1
			}
			;;
		state)
			validate_state "$atomic_temp" || {
				discard_atomic_temps
				return 1
			}
			;;
	esac
	if ! /bin/busybox sync "$atomic_temp"; then
		discard_atomic_temps
		return 1
	fi
	if ! /bin/busybox mv -f -- "$atomic_temp" "$atomic_target"; then
		discard_atomic_temps
		return 1
	fi
	atomic_temp=
	/bin/busybox sync "$atomic_parent" || return 1
	[ ! -L "$atomic_target" ] || return 1
	published_state=$(
		/bin/busybox stat -c '%u:%g:%a:%F' -- "$atomic_target"
	) || return 1
	[ "$published_state" = "$atomic_owner:${atomic_mode#0}:regular file" ] ||
		return 1
	published_digest=$(file_digest "$atomic_target") || return 1
	[ "$published_digest" = "$atomic_digest" ] || return 1
	case $atomic_kind in
		machine_id) validate_machine_id "$atomic_target" ;;
		hostname) validate_hostname_file "$atomic_target" ;;
		authorized_keys) validate_authorized_keys "$atomic_target" >/dev/null ;;
		receipt) validate_receipt "$atomic_target" ;;
		state) validate_state "$atomic_target" ;;
	esac
}

publish_receipt() {
	receipt_result=$1
	receipt_reason=$2
	case $receipt_result in
		ready)
			[ -z "$receipt_reason" ] || return 1
			;;
		degraded)
			[ -n "$receipt_reason" ] || return 1
			;;
		*) return 1 ;;
	esac
	case $receipt_reason in
		*'	'*|*'
'*) return 1 ;;
	esac
	atomic_write receipt || return 1
	atomic_write state
}

degrade() {
	degraded_reason=$1
	if ! cleanup_metadata_work; then
		error 'cannot remove private first-boot metadata staging'
		degraded_reason=${degraded_reason}_metadata_cleanup_failed
	fi
	if ! publish_receipt degraded "$degraded_reason"; then
		error "cannot publish degraded first-boot receipt: $degraded_reason"
	fi
	console_result degraded
	error "first boot degraded: $degraded_reason"
	exit 1
}

degrade_after_access() {
	degraded_reason=$1
	if ! cleanup_grow_work; then
		error 'cannot remove private storage-growth staging'
		degraded_reason=${degraded_reason}_storage_cleanup_failed
	fi
	if ! publish_receipt degraded "$degraded_reason"; then
		error "cannot publish degraded first-boot receipt: $degraded_reason"
	fi
	console_result degraded
	error "first boot degraded: $degraded_reason"
	# Access is already complete. Returning success lets OpenRC start sshd even
	# though the durable receipt and console correctly report degraded storage.
	exit 0
}

if [ -r "$dmi_path" ] && [ ! -L "$dmi_path" ]; then
	if dmi_vendor=$(
		/bin/busybox awk '
				NR == 1 {
					gsub(/\t/, " ")
					gsub(/\r/, " ")
					printf "%s", $0
					found = 1
					exit
				}
				END { exit found ? 0 : 1 }
			' "$dmi_path"
	); then
		:
	else
		dmi_vendor=unavailable
	fi
else
	dmi_vendor=unavailable
fi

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
	if ! atomic_write machine_id; then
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
	host_key_created=no
elif [ ! -e "$host_key_path" ] && [ ! -e "$host_public_path" ]; then
	if ! atomic_write host_key; then
		degrade host_key_generation_failed
	fi
	host_key_created=yes
else
	degrade host_key_incomplete
fi

if ! /usr/sbin/sshd -t -f /etc/ssh/sshd_config >/dev/null 2>&1; then
	if [ "$host_key_created" = yes ]; then
		if ! remove_new_host_key; then
			degrade sshd_validation_cleanup_failed
		fi
	fi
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
	if [ "$host_key_created" = yes ]; then
		if ! remove_new_host_key; then
			degrade host_key_config_cleanup_failed
		fi
	fi
	degrade host_key_config_invalid
fi
host_key_fingerprint=$(host_fingerprint "$host_public_path") ||
	degrade host_key_fingerprint_invalid

if [ ! -f "$hostname_path" ] || [ -L "$hostname_path" ] ||
	! validate_hostname_file "$hostname_path"
then
	degrade existing_hostname_invalid
fi
applied_hostname=$(read_valid_hostname "$hostname_path") ||
	degrade existing_hostname_read_failed

if ! prepare_metadata_work; then
	degrade metadata_staging_failed
fi

dmi_serial_capture=$metadata_work_dir/dmi-serial
if [ ! -r "$dmi_serial_path" ] || [ -L "$dmi_serial_path" ]; then
	degrade dmi_serial_unavailable
fi
if ! /bin/busybox head -c $((IMDS_ID_MAX_BYTES + 1)) \
	"$dmi_serial_path" > "$dmi_serial_capture"
then
	degrade dmi_serial_read_failed
fi
dmi_serial_size=$(
	/bin/busybox stat -c '%s' -- "$dmi_serial_capture"
) || degrade dmi_serial_stat_failed
if [ "$dmi_serial_size" -gt "$IMDS_ID_MAX_BYTES" ]; then
	degrade dmi_serial_oversized
fi
dmi_serial=$(read_instance_identifier "$dmi_serial_capture") ||
	degrade dmi_serial_invalid

metadata_id_path=$metadata_work_dir/id
if fetch_metadata_leaf id "$IMDS_ID_MAX_BYTES" "$metadata_id_path"; then
	:
else
	metadata_fetch_status=$?
	if [ "$metadata_fetch_status" -eq 2 ]; then
		degrade imds_id_oversized
	fi
	degrade imds_id_fetch_exhausted
fi
instance_id=$(read_instance_identifier "$metadata_id_path") ||
	degrade imds_id_invalid
if [ "$dmi_serial" != "$instance_id" ]; then
	degrade instance_id_dmi_mismatch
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
if metadata_hostname=$(read_valid_hostname "$metadata_hostname_path"); then
	applied_hostname=$metadata_hostname
	if ! atomic_write hostname; then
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
if ! atomic_write authorized_keys; then
	degrade authorized_keys_install_failed
fi
authorized_key_count=$validated_authorized_key_count

if ! /usr/sbin/sshd -t -f /etc/ssh/sshd_config >/dev/null 2>&1; then
	degrade sshd_access_validation_failed
fi
if ! cleanup_metadata_work; then
	degrade metadata_cleanup_failed
fi

printf '[ajo] access-ready instance_id=%s hostname=%s authorized_key_count=%s\n' \
	"$instance_id" "$applied_hostname" "$authorized_key_count"
if ! grow_root_filesystem; then
	degrade_after_access "$grow_failure_reason"
fi
if ! /usr/local/libexec/ajo/app-boundary initialize; then
	degrade_after_access resource_boundaries_failed
fi
if ! publish_receipt ready ''; then
	degrade_after_access ready_receipt_write_failed
fi
if ! render_ingress_site; then
	degrade_after_access ingress_site_render_failed
fi
if ! seal_metadata_route; then
	degrade_after_access metadata_route_seal_failed
fi
host_ready
console_result ready
exit 0
