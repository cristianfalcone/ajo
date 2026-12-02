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

tab=$(printf '\t')
newline='
'
refuse() {
	printf 'backup-kit: %s\n' "$1" >&2
	exit 1
}

# value <snapshot> <key> <separator>: the key's one non-empty value, refused
# when the key is missing, repeated or malformed.
value() {
	/bin/busybox awk -F "$3" -v wanted="$2" '
		$1 == wanted { count++; result = $2; valid = NF == 2 && $2 != "" }
		END { if (count != 1 || !valid) exit 1; print result }
	' <<EOF
$1
EOF
}

# Each source is read once, so the kit never mixes two generations of it.
snapshot() {
	[ ! -L "$1" ] && [ -f "$1" ] || refuse "$2"
	/bin/busybox cat -- "$1" || refuse "cannot read $1"
}
drive=$(snapshot /var/lib/ajo-bkp/drive.tsv \
	'no sealed drive connection; run backup-connect first') || exit 1
projection=$(snapshot /var/lib/ajo-state/bkp/last.tsv \
	'the coordinator has not published its projection yet') || exit 1
env_file=/var/lib/ajo-env/bkp.env
settings=$(snapshot "$env_file" "$env_file is missing") || exit 1
case $drive in "ajo.bkp.drive/v1$newline"*) ;; *) refuse 'the sealed record is not ajo.bkp.drive/v1' ;; esac
case $projection in "ajo.bkp.state/v1$newline"*) ;; *) refuse 'the projection is not ajo.bkp.state/v1' ;; esac

kit=ajo.bkp.kit/v1
for field in client_id client_secret permission_id root_id; do
	field_value=$(value "$drive" "$field" "$tab") ||
		refuse "the sealed record does not name exactly one $field"
	kit=$kit$newline$field$tab$field_value
done
writer=$(value "$projection" writer_public_key_ed25519 "$tab") ||
	refuse 'the projection does not name exactly one writer public key'
fingerprint=$(value "$projection" age_recipient_fingerprint "$tab") ||
	refuse 'the projection does not name exactly one recipient fingerprint'
recipient=$(value "$settings" AJO_BKP_RECIPIENT =) ||
	refuse "$env_file does not define AJO_BKP_RECIPIENT exactly once"
# The coordinator seals every generation to the recipient it hashed; a kit
# carrying any other recipient could not decrypt them.
recipient_hash=$(printf '%s' "$recipient" | /bin/busybox sha256sum)
[ "${recipient_hash%% *}" = "$fingerprint" ] ||
	refuse "$env_file names a recipient the coordinator does not use; restart the coordinator or restore the recipient"
kit=$kit${newline}writer_public_key_ed25519$tab$writer${newline}age_recipient$tab$recipient

# The kit carries the OAuth client secret: a redirect may only land in a
# private file the caller owns. Terminals and pipes pass.
sink=$(/bin/busybox stat -L -c '%F %u %a %h' "/proc/$$/fd/1") ||
	refuse 'cannot inspect standard output'
case $sink in
	'regular file '* | 'regular empty file '*)
		[ "${sink#regular*file }" = "$(/bin/busybox id -u) 600 1" ] ||
			refuse 'redirect only to a private file you own (mode 0600, one link) or a pipe'
		;;
esac

printf '%s\n' "$kit"
printf '[ajo] staple your age IDENTITY (never stored on this host) to this record\n' >&2
printf '[ajo] keep two offline copies; a fresh host recovers with backup-connect and the pins above\n' >&2
