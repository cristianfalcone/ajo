#!/bin/sh
# Sign a release directory build.sh wrote, or verify a signed one. The
# directory is named by its release tag, and checksums.sha256 names every
# asset <tag>/<asset>, so one signature over that file binds each asset to the
# tag, checked against the key packages/ajo-kit-server/allowed_signers pins.
# Clients order releases by the manifest's source_date_epoch, so sign takes
# the previous release's manifest and refuses one that is not strictly later.
set -eu

LC_ALL=C
export LC_ALL

# The public artifacts repository; a placeholder until it is named.
repository=OWNER/REPOSITORY
# The signing identity, whose key allowed_signers pins.
principal=release@ajo.dev
namespace=ajo-release
assets='image.raw.bz2 admin.oci manifest.tsv inputs.lock'

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)
allowed_signers=${script_dir%/*}/packages/ajo-kit-server/allowed_signers

log() {
	printf '[ajo] %s\n' "$1"
}

error() {
	printf '[ajo] [error] %s\n' "$1" >&2
}

die() {
	error "$1"
	exit 1
}

# Print a failed tool's captured output as error lines, then stop.
die_with_output() {
	printf '%s\n' "$2" | while IFS= read -r output_line; do
		[ -z "$output_line" ] || error "$output_line"
	done
	die "$1"
}

usage() {
	for usage_line in \
		'Usage: release.sh sign <release-directory> <signing-key> <previous-manifest|first>' \
		'       release.sh verify <release-directory>' \
		'' \
		'sign checks the checksums and that the source_date_epoch in' \
		'manifest.tsv is later than in the manifest of the previous release' \
		'(first for the first release), writes checksums.sha256.sig with the' \
		'key (a private key, or a public key whose private half ssh-agent' \
		'holds), then verifies it. verify checks the signature against' \
		'packages/ajo-kit-server/allowed_signers, then every checksum.'
	do
		printf '%s%s\n' "$1" "$usage_line"
	done
}

# Resolve the directory and check that checksums.sha256 names exactly its
# assets, in the build's order, under its own tag, and that the manifest names
# the same tag; sha256sum -c alone would check whatever directory the file
# names.
open_release() {
	[ -d "$1" ] && [ ! -L "$1" ] || die "release directory is missing or a link: $1"
	dir=$(CDPATH='' cd -- "$1" && pwd -P) || die "cannot resolve release directory: $1"
	# check_sums runs from the parent, and cd to the empty parent of a
	# directory under / would stay in the working directory.
	case $dir in
		/*/*) ;;
		*) die "release directory is directly under /: $dir" ;;
	esac
	tag=${dir##*/}
	case $tag in
		'' | *[!a-z0-9.-]* | .*) die "release directory is not named by a tag: $dir" ;;
	esac
	for asset in $assets checksums.sha256; do
		[ -f "$dir/$asset" ] && [ ! -L "$dir/$asset" ] ||
			die "release asset is missing or a link: $asset"
	done
	awk -v tag="$tag" -v assets="$assets" '
		BEGIN { count = split(assets, expected, " ") }
		NF != 2 || length($1) != 64 || $1 ~ /[^0-9a-f]/ ||
		    $2 != tag "/" expected[NR] { invalid = 1 }
		END { exit invalid || NR != count }
	' "$dir/checksums.sha256" ||
		die "checksums.sha256 does not name the assets of $tag"
	# The manifest's one release line is the tag every host of the image
	# records, so it must be the directory's.
	awk -F '\t' -v tag="$tag" '
		$1 == "release" { count++; if (NF != 2 || $2 != tag) invalid = 1 }
		END { exit invalid || count != 1 }
	' "$dir/manifest.tsv" ||
		die "manifest.tsv does not name the release $tag"
}

# The one source_date_epoch a manifest names, as clients read it.
epoch_of() {
	awk -F '\t' '
		$1 == "source_date_epoch" { count++; epoch = $2
			if (NF != 2 || epoch !~ /^(0|[1-9][0-9]*)$/ || length(epoch) > 12) invalid = 1 }
		END { if (invalid || count != 1) exit 1; print epoch }
	' "$1"
}

check_sums() {
	sums_output=$(CDPATH='' cd -- "${dir%/*}" &&
		sha256sum -c "$tag/checksums.sha256" 2>&1) ||
		die_with_output 'a release asset does not match checksums.sha256' \
			"$(printf '%s\n' "$sums_output" | grep -v ': OK$')"
}

check_signature() {
	[ -f "$dir/checksums.sha256.sig" ] && [ ! -L "$dir/checksums.sha256.sig" ] ||
		die 'the release has no signature: checksums.sha256.sig'
	signature_output=$(ssh-keygen -Y verify -f "$allowed_signers" \
		-I "$principal" -n "$namespace" -s "$dir/checksums.sha256.sig" \
		< "$dir/checksums.sha256" 2>&1) ||
		die_with_output 'the signature does not verify against allowed_signers' \
			"$signature_output"
}

for tool in awk grep sha256sum ssh-keygen; do
	command -v "$tool" >/dev/null 2>&1 || die "required command is unavailable: $tool"
done

case $#:${1:-} in
	4:sign)
		open_release "$2"
		signature=$dir/checksums.sha256.sig
		# ssh-keygen asks before replacing a signature; a signed release stays.
		[ ! -e "$signature" ] && [ ! -L "$signature" ] ||
			die "the release is already signed: $signature"
		check_sums
		epoch=$(epoch_of "$dir/manifest.tsv") ||
			die 'manifest.tsv has no valid source_date_epoch'
		if [ "$4" != first ]; then
			[ -f "$4" ] || die "the previous manifest is missing: $4"
			previous=$(epoch_of "$4") ||
				die "the previous manifest has no valid source_date_epoch: $4"
			[ "$epoch" -gt "$previous" ] ||
				die "source_date_epoch $epoch is not later than the previous release's $previous"
		fi
		if ! sign_output=$(ssh-keygen -Y sign -f "$3" -n "$namespace" \
			"$dir/checksums.sha256" 2>&1)
		then
			rm -f -- "$signature"
			die_with_output 'cannot sign checksums.sha256' "$sign_output"
		fi
		# A signature clients would refuse is not left beside the release.
		(check_signature) || {
			rm -f -- "$signature"
			exit 1
		}
		chmod 0644 "$signature" || die 'cannot set the signature mode'
		log "signed $tag"
		log "publish it from $dir:"
		log "gh release create $tag $assets checksums.sha256 checksums.sha256.sig --repo $repository --title $tag --notes 'HostImage $tag'"
		;;
	2:verify)
		open_release "$2"
		check_signature
		check_sums
		log "verified $tag"
		;;
	1:-h | 1:--help)
		usage '[ajo] '
		;;
	*)
		error 'invalid arguments'
		usage '[ajo] [error] ' >&2
		exit 2
		;;
esac
