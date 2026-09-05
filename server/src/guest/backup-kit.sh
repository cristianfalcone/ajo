#!/bin/sh
# BusyBox awk/sh and generated configuration own the literal dollar expressions.
# shellcheck disable=SC2016
# backup-kit: emit the offline recovery kit record on stdout. The kit is
# everything a fresh host needs to reclaim the backup target after total
# loss -- the OAuth client identity, the pinned account fingerprint, the
# root folder ID, the writer public key that verifies pre-loss chains, and
# the age recipient. It deliberately carries no host credential: the
# refresh token dies with the host and a recovered host re-authorizes with
# the same client. The owner staples their age identity to it offline and
# keeps two copies; nothing of the kit stays on this machine.
set -eu
LC_ALL=C
export LC_ALL
cd /

[ "$#" -eq 0 ] || {
	printf 'backup-kit: takes no arguments\n' >&2
	exit 1
}

value() {
	/bin/busybox awk -F '\t' -v wanted="$2" \
		'$1 == wanted && NF == 2 { print $2; found++ } END { exit found != 1 }' "$1"
}

record=/var/lib/ajo-bkp/drive.tsv
if [ -L "$record" ] || [ ! -f "$record" ]; then
	printf 'backup-kit: no sealed drive connection; run backup-connect first\n' >&2
	exit 1
fi
projection=/var/lib/ajo-state/bkp/last.tsv
if [ -L "$projection" ] || [ ! -f "$projection" ]; then
	printf 'backup-kit: the coordinator has not published its projection yet\n' >&2
	exit 1
fi
env_file=/var/lib/ajo-env/bkp.env
if [ -L "$env_file" ] || [ ! -f "$env_file" ]; then
	printf 'backup-kit: %s is missing\n' "$env_file" >&2
	exit 1
fi

kit_client_id=$(value "$record" client_id) || {
	printf 'backup-kit: the sealed record names no client identity\n' >&2
	exit 1
}
kit_client_secret=$(value "$record" client_secret) || {
	printf 'backup-kit: the sealed record names no client credential\n' >&2
	exit 1
}
kit_account=$(value "$record" permission_id) || {
	printf 'backup-kit: the sealed record names no account fingerprint\n' >&2
	exit 1
}
kit_root=$(value "$record" root_id) || {
	printf 'backup-kit: the sealed record names no root folder\n' >&2
	exit 1
}
kit_writer=$(value "$projection" writer_public_key_ed25519) || {
	printf 'backup-kit: the projection names no writer public key\n' >&2
	exit 1
}
kit_recipient=$(/bin/busybox sed -n 's/^AJO_BKP_RECIPIENT=//p' "$env_file")
case $kit_recipient in
	age1*) ;;
	*)
		printf 'backup-kit: %s does not define AJO_BKP_RECIPIENT\n' "$env_file" >&2
		exit 1
		;;
esac

printf 'ajo.bkp.kit/v1\n'
printf 'client_id\t%s\n' "$kit_client_id"
printf 'client_secret\t%s\n' "$kit_client_secret"
printf 'permission_id\t%s\n' "$kit_account"
printf 'root_id\t%s\n' "$kit_root"
printf 'writer_public_key_ed25519\t%s\n' "$kit_writer"
printf 'age_recipient\t%s\n' "$kit_recipient"
printf '[ajo] staple your age IDENTITY (never stored on this host) to this record\n' >&2
printf '[ajo] keep two offline copies; a fresh host recovers with backup-connect and the pins above\n' >&2
