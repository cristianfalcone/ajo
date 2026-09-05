#!/bin/sh
# Private inputs module; shares the command's validated context.
# shellcheck disable=SC2154
sha256_file() {
	file_sha=$(sha256sum "$1") ||
		die 'cannot hash an input blob'
	file_sha=${file_sha%% *}
	is_sha256 "$file_sha" ||
		die 'hash command returned an invalid digest'
	printf '%s\n' "$file_sha"
}

file_size() {
	stat -c '%s' "$1" ||
		die 'cannot inspect an input blob'
}

verify_blob() {
	blob_path=$1
	expected_sha=$2
	expected_size=$3
	[ -f "$blob_path" ] && [ ! -L "$blob_path" ] ||
		die "required cached input is unavailable: ${blob_path##*/}"
	[ "$(file_size "$blob_path")" = "$expected_size" ] ||
		die "cached input size does not match the lock: ${blob_path##*/}"
	[ "$(sha256_file "$blob_path")" = "$expected_sha" ] ||
		die "cached input digest does not match the lock: ${blob_path##*/}"
}

cache_blob_path() {
	blob_kind=$1
	blob_name=$2
	blob_file=$3
	case $blob_file in
		*/* | '' | .*) die 'cached input filename is invalid' ;;
	esac
	case $blob_kind in
		base | checksum | signature)
			printf '%s/release/%s\n' "$cache_dir" "$blob_file"
			;;
		trust)
			printf '%s/keys/%s\n' "$cache_dir" "$blob_file"
			;;
		repository)
			case $blob_name in
				main | community) ;;
				*) die 'cached repository name is invalid' ;;
			esac
			printf '%s/repositories/%s/%s\n' \
				"$cache_dir" "$blob_name" "$blob_file"
			;;
		package)
			printf '%s/packages/%s\n' "$cache_dir" "$blob_file"
			;;
		*) die 'cached input kind is invalid' ;;
	esac
}

verify_cached_blobs() {
	verified_dir=$work_dir/verified
	mkdir -p "$verified_dir" ||
		die 'cannot initialize verified input snapshots'

	tab=$(printf '\t')
	while IFS="$tab" read -r blob_kind blob_name blob_file blob_sha blob_size
	do
		blob_path=$(cache_blob_path "$blob_kind" "$blob_name" "$blob_file")
		verify_blob "$blob_path" "$blob_sha" "$blob_size"
		verified_blob=$verified_dir/$blob_sha
		if [ ! -e "$verified_blob" ] && [ ! -L "$verified_blob" ]; then
			cp "$blob_path" "$verified_blob" ||
				die 'cannot snapshot a verified input'
			chmod 0400 "$verified_blob" ||
				die 'cannot protect a verified input snapshot'
		fi
		verify_blob "$verified_blob" "$blob_sha" "$blob_size"
	done < "$work_dir/state/blobs.tsv"
}

store_blob() {
	source_blob=$1
	blob_kind=$2
	blob_name=$3
	blob_file=$4
	expected_sha=$5
	expected_size=$6
	verify_blob "$source_blob" "$expected_sha" "$expected_size"
	stored_path=$(cache_blob_path "$blob_kind" "$blob_name" "$blob_file")
	stored_dir=${stored_path%/*}
	mkdir -p "$stored_dir" ||
		die 'cannot initialize an input cache directory'
	[ -d "$stored_dir" ] && [ ! -L "$stored_dir" ] ||
		die 'input cache directory is unsafe'
	chmod 0700 "$stored_dir" ||
		die 'cannot protect an input cache directory'

	if [ -f "$stored_path" ] && [ ! -L "$stored_path" ] &&
		[ "$(file_size "$stored_path")" = "$expected_size" ] &&
		[ "$(sha256_file "$stored_path")" = "$expected_sha" ]
	then
		return 0
	fi
	[ ! -L "$stored_path" ] && [ ! -d "$stored_path" ] ||
		die 'cached input path is unsafe'

	cache_temp=$(mktemp "$stored_dir/.ajo-blob.XXXXXX") ||
		die 'cannot create an input cache temporary'
	cp "$source_blob" "$cache_temp" ||
		die 'cannot stage a cached input'
	chmod 0444 "$cache_temp" ||
		die 'cannot protect a cached input'
	verify_blob "$cache_temp" "$expected_sha" "$expected_size"
	mv -f "$cache_temp" "$stored_path" ||
		die 'cannot publish a cached input'
	cache_temp=
	verify_blob "$stored_path" "$expected_sha" "$expected_size"
}

locked_blob_path() {
	lookup_kind=$1
	lookup_name=$2
	lookup_sha=$(awk -F '\t' \
		-v kind="$lookup_kind" -v name="$lookup_name" '
			$1 == kind && $2 == name {
				if (++matches == 1)
					sha = $4
			}
			END {
				if (matches != 1)
					exit 1
				print sha
			}
		' "$work_dir/state/blobs.tsv") ||
		die 'inputs lock has an unresolved blob'
	[ -n "$verified_dir" ] ||
		die 'cached inputs have not been verified'
	verified_lookup=$verified_dir/$lookup_sha
	[ -f "$verified_lookup" ] && [ ! -L "$verified_lookup" ] ||
		die 'verified input snapshot is unavailable'
	printf '%s\n' "$verified_lookup"
}

sha512_file() {
	file_sha512=$(sha512sum "$1") ||
		die 'cannot calculate SHA-512 for an input blob'
	file_sha512=${file_sha512%% *}
	[ "${#file_sha512}" -eq 128 ] ||
		die 'SHA-512 command returned an invalid digest'
	case $file_sha512 in
		*[!0-9a-f]*) die 'SHA-512 command returned an invalid digest' ;;
	esac
	printf '%s\n' "$file_sha512"
}

verify_published_checksum() {
	checksum_path=$1
	checksum_algorithm=$2
	checksum_expected=$3
	checksum_filename=$4
	awk -v expected="$checksum_expected" -v filename="$checksum_filename" '
		NF == 2 && $1 == expected && $2 == filename {
			matches++
			next
		}
		{
			invalid = 1
		}
		END {
			exit invalid || matches != 1
		}
	' "$checksum_path" ||
		die "published $checksum_algorithm checksum is invalid"
}

verify_release_files() {
	release_base=$1
	release_signature=$2
	release_checksum256=$3
	release_checksum512=$4
	release_key=$5
	release_filename=$6
	[ "$(sha256_file "$release_base")" = "$ALPINE_BASE_SHA256" ] ||
		die 'minirootfs SHA-256 is invalid'
	[ "$(sha512_file "$release_base")" = "$ALPINE_BASE_SHA512" ] ||
		die 'minirootfs SHA-512 is invalid'
	[ "$(file_size "$release_base")" = "$ALPINE_BASE_SIZE" ] ||
		die 'minirootfs size is invalid'
	verify_published_checksum "$release_checksum256" sha256 \
		"$ALPINE_BASE_SHA256" "$release_filename"
	verify_published_checksum "$release_checksum512" sha512 \
		"$ALPINE_BASE_SHA512" "$release_filename"

	gpg_home=$(mktemp -d "$work_dir/gnupg.XXXXXX") ||
		die 'cannot create GPG work directory'
	chmod 0700 "$gpg_home"
	if ! gpg --no-options --no-autostart --batch --homedir "$gpg_home" \
		--with-colons --import-options show-only --import "$release_key" \
		>"$work_dir/release-key.txt" 2>"$work_dir/gpg.log"; then
		die 'cannot inspect Alpine release key'
	fi
	release_fingerprint=$(awk -F ':' '
		$1 == "pub" { pubs++ }
		$1 == "fpr" && !fingerprint { fingerprint = $10 }
		END {
			if (pubs != 1 || !fingerprint)
				exit 1
			print fingerprint
		}
	' "$work_dir/release-key.txt") ||
		die 'Alpine release key structure is invalid'
	[ "$release_fingerprint" = "$ALPINE_RELEASE_KEY_FINGERPRINT" ] ||
		die 'Alpine release key fingerprint is invalid'

	gpg --no-options --no-autostart --batch --homedir "$gpg_home" \
		--import "$release_key" >>"$work_dir/gpg.log" 2>&1 ||
		die 'cannot import Alpine release key'
	if ! gpg --no-options --no-autostart --batch --homedir "$gpg_home" \
		--status-fd 1 --verify "$release_signature" "$release_base" \
		>"$work_dir/signature.status" 2>>"$work_dir/gpg.log"; then
		die 'Alpine minirootfs signature is invalid'
	fi
	grep -Fq \
		"[GNUPG:] VALIDSIG $ALPINE_RELEASE_KEY_FINGERPRINT " \
		"$work_dir/signature.status" ||
		die 'Alpine minirootfs signature has an unexpected signer'
}

verify_release_artifacts() {
	release_base=$(locked_blob_path base minirootfs)
	release_signature=$(locked_blob_path signature minirootfs)
	release_checksum256=$(locked_blob_path checksum sha256)
	release_checksum512=$(locked_blob_path checksum sha512)
	release_key=$(locked_blob_path trust release)
	verify_release_files \
		"$release_base" \
		"$release_signature" \
		"$release_checksum256" \
		"$release_checksum512" \
		"$release_key" \
		"$base_file"
}

extract_base_file() {
	release_base=$1
	extract_root=$2
	tar -tzf "$release_base" > "$work_dir/archive.list" ||
		die 'cannot inspect Alpine minirootfs'
	awk -F '/' '
		substr($0, 1, 1) == "/" { invalid = 1 }
		{
			for (component = 1; component <= NF; component++)
				if ($component == "..")
					invalid = 1
		}
		END { exit invalid }
	' "$work_dir/archive.list" ||
		die 'Alpine minirootfs contains an unsafe path'
	mkdir "$extract_root"
	tar -xzf "$release_base" -C "$extract_root" ||
		die 'cannot extract Alpine minirootfs'
	[ -x "$extract_root/sbin/apk" ] &&
		[ ! -L "$extract_root/sbin/apk" ] ||
		die 'signed minirootfs does not contain apk'
}

extract_verified_base() {
	extract_root=$1
	release_base=$(locked_blob_path base minirootfs)
	extract_base_file "$release_base" "$extract_root"
}
