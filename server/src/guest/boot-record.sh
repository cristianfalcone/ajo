#!/bin/sh
# Boot hostname validation and public host-state codecs; context comes from first-boot.
# BusyBox awk owns literal fields; the boot caller supplies state values.
# shellcheck disable=SC2016,SC2154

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
