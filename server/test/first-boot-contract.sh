#!/bin/sh
set -u

export LC_ALL=C

log() {
	printf '[ajo] %s\n' "$*"
}

error() {
	printf '[ajo] [error] %s\n' "$*" >&2
}

usage() {
	error 'usage: first-boot-contract.sh identity CLONE_A_ROOT CLONE_B_ROOT'
	error 'usage: first-boot-contract.sh grow EVIDENCE_TSV'
	exit 2
}

identity_fingerprint() {
	identity_root=$1
	identity_private=$identity_root/etc/ssh/ssh_host_ed25519_key
	identity_public=$identity_private.pub

	[ -d "$identity_root" ] && [ ! -L "$identity_root" ] || {
		error 'clone root is not a safe directory'
		return 1
	}
	[ -f "$identity_private" ] && [ ! -L "$identity_private" ] || {
		error 'clone is missing its SSH host private key'
		return 1
	}
	[ -f "$identity_public" ] && [ ! -L "$identity_public" ] || {
		error 'clone is missing its SSH host public key'
		return 1
	}

	identity_output=$(ssh-keygen -l -E sha256 -f "$identity_public" 2>/dev/null)
	identity_status=$?
	[ "$identity_status" -eq 0 ] || {
		error 'clone SSH host public key is invalid'
		return 1
	}

	identity_bits=${identity_output%% *}
	identity_rest=${identity_output#* }
	[ "$identity_rest" != "$identity_output" ] || {
		error 'clone SSH host public key has unexpected evidence'
		return 1
	}
	identity_fingerprint=${identity_rest%% *}
	[ "$identity_bits" = 256 ] || {
		error 'clone SSH host public key has unexpected evidence'
		return 1
	}
	case $identity_fingerprint in
		SHA256:?*) ;;
		*)
			error 'clone SSH host key fingerprint is invalid'
			return 1
			;;
	esac
	case $identity_output in
		*' (ED25519)') ;;
		*)
			error 'clone SSH host key algorithm is not Ed25519'
			return 1
			;;
	esac

	printf '%s\n' "$identity_fingerprint"
}

positive_decimal() {
	case $1 in
		''|*[!0-9]*) return 1 ;;
	esac
	[ "$1" -gt 0 ] 2>/dev/null
}

read_grow_evidence() {
	grow_evidence=$1
	[ -f "$grow_evidence" ] && [ ! -L "$grow_evidence" ] || {
		error 'grow evidence is not a safe regular file'
		return 1
	}

	grow_schema_seen=no
	grow_disk_before_seen=no
	grow_disk_after_seen=no
	grow_partition_before_seen=no
	grow_partition_after_seen=no
	grow_filesystem_before_seen=no
	grow_filesystem_after_seen=no
	grow_expected_partition_seen=no
	grow_expected_filesystem_seen=no
	grow_line_count=0
	grow_tab=$(printf '\t')

	while IFS="$grow_tab" read -r grow_field grow_value grow_extra ||
		[ -n "$grow_field$grow_value$grow_extra" ]
	do
		grow_line_count=$((grow_line_count + 1))
		[ -n "$grow_field" ] && [ -n "$grow_value" ] &&
			[ -z "$grow_extra" ] || {
			error 'grow evidence has an invalid row'
			return 1
		}
		case $grow_field in
			schema)
				[ "$grow_schema_seen" = no ] || {
					error 'grow evidence contains a duplicate field'
					return 1
				}
				grow_schema=$grow_value
				grow_schema_seen=yes
				;;
			disk_before_bytes)
				[ "$grow_disk_before_seen" = no ] || {
					error 'grow evidence contains a duplicate field'
					return 1
				}
				grow_disk_before=$grow_value
				grow_disk_before_seen=yes
				;;
			disk_after_bytes)
				[ "$grow_disk_after_seen" = no ] || {
					error 'grow evidence contains a duplicate field'
					return 1
				}
				grow_disk_after=$grow_value
				grow_disk_after_seen=yes
				;;
			partition_before_bytes)
				[ "$grow_partition_before_seen" = no ] || {
					error 'grow evidence contains a duplicate field'
					return 1
				}
				grow_partition_before=$grow_value
				grow_partition_before_seen=yes
				;;
			partition_after_bytes)
				[ "$grow_partition_after_seen" = no ] || {
					error 'grow evidence contains a duplicate field'
					return 1
				}
				grow_partition_after=$grow_value
				grow_partition_after_seen=yes
				;;
			filesystem_before_bytes)
				[ "$grow_filesystem_before_seen" = no ] || {
					error 'grow evidence contains a duplicate field'
					return 1
				}
				grow_filesystem_before=$grow_value
				grow_filesystem_before_seen=yes
				;;
			filesystem_after_bytes)
				[ "$grow_filesystem_after_seen" = no ] || {
					error 'grow evidence contains a duplicate field'
					return 1
				}
				grow_filesystem_after=$grow_value
				grow_filesystem_after_seen=yes
				;;
			expected_partition_bytes)
				[ "$grow_expected_partition_seen" = no ] || {
					error 'grow evidence contains a duplicate field'
					return 1
				}
				grow_expected_partition=$grow_value
				grow_expected_partition_seen=yes
				;;
			expected_filesystem_min_bytes)
				[ "$grow_expected_filesystem_seen" = no ] || {
					error 'grow evidence contains a duplicate field'
					return 1
				}
				grow_expected_filesystem=$grow_value
				grow_expected_filesystem_seen=yes
				;;
			*)
				error 'grow evidence contains an unknown field'
				return 1
				;;
		esac
	done <"$grow_evidence"

	[ "$grow_line_count" -eq 9 ] &&
		[ "$grow_schema_seen" = yes ] &&
		[ "$grow_disk_before_seen" = yes ] &&
		[ "$grow_disk_after_seen" = yes ] &&
		[ "$grow_partition_before_seen" = yes ] &&
		[ "$grow_partition_after_seen" = yes ] &&
		[ "$grow_filesystem_before_seen" = yes ] &&
		[ "$grow_filesystem_after_seen" = yes ] &&
		[ "$grow_expected_partition_seen" = yes ] &&
		[ "$grow_expected_filesystem_seen" = yes ] || {
		error 'grow evidence is incomplete'
		return 1
	}
	[ "$grow_schema" = ajo.first-boot.grow.v1 ] || {
		error 'grow evidence schema is invalid'
		return 1
	}
	for grow_number in \
		"$grow_disk_before" \
		"$grow_disk_after" \
		"$grow_partition_before" \
		"$grow_partition_after" \
		"$grow_filesystem_before" \
		"$grow_filesystem_after" \
		"$grow_expected_partition" \
		"$grow_expected_filesystem"
	do
		positive_decimal "$grow_number" || {
			error 'grow evidence contains an invalid byte count'
			return 1
		}
	done
}

verify_grow_evidence() {
	read_grow_evidence "$1" || return 1
	[ "$grow_disk_after" -gt "$grow_disk_before" ] || {
		error 'test disk was not enlarged before boot'
		return 1
	}
	[ "$grow_partition_before" -le "$grow_disk_before" ] &&
		[ "$grow_filesystem_before" -le "$grow_partition_before" ] || {
		error 'grow evidence has impossible initial sizes'
		return 1
	}
	[ "$grow_expected_partition" -gt "$grow_partition_before" ] &&
		[ "$grow_expected_partition" -le "$grow_disk_after" ] || {
		error 'grow evidence has an invalid partition target'
		return 1
	}
	[ "$grow_partition_after" -eq "$grow_expected_partition" ] || {
		error 'root partition did not reach its expected size'
		return 1
	}
	[ "$grow_filesystem_after" -gt "$grow_filesystem_before" ] &&
		[ "$grow_filesystem_after" -ge "$grow_expected_filesystem" ] &&
		[ "$grow_filesystem_after" -le "$grow_partition_after" ] || {
		error 'root filesystem did not reach its expected minimum size'
		return 1
	}
}

case ${1:-} in
	identity)
		[ "$#" -eq 3 ] || usage
		command -v ssh-keygen >/dev/null 2>&1 || {
			error 'required command not found: ssh-keygen'
			exit 1
		}

		clone_a_fingerprint=$(identity_fingerprint "$2")
		clone_a_status=$?
		[ "$clone_a_status" -eq 0 ] || exit 1
		clone_b_fingerprint=$(identity_fingerprint "$3")
		clone_b_status=$?
		[ "$clone_b_status" -eq 0 ] || exit 1

		[ "$clone_a_fingerprint" != "$clone_b_fingerprint" ] || {
			error 'SSH host key is shared by both clones'
			exit 1
		}
		log 'first-boot identity contract passed'
		;;
	grow)
		[ "$#" -eq 2 ] || usage
		verify_grow_evidence "$2" || exit 1
		log 'first-boot grow contract passed'
		;;
	*) usage ;;
esac
