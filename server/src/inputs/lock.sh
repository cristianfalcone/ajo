#!/bin/sh
# Private inputs module: resolve the Alpine inputs and write the lock. Every
# row is checked against a pinned key when it is downloaded: the release key
# and the APK key by their SHA-256 in inputs.conf, the minirootfs by its
# signature and the indexes and packages by apk.
# shellcheck disable=SC2154

# Download one input over HTTPS, without redirects or proxies.
download() {
	case $2 in
		https://*) ;;
		*) die "refusing a non-HTTPS input URL: $2" ;;
	esac
	download_file=$staged/$1
	mkdir -p "${download_file%/*}" || die 'cannot stage an Alpine input'
	wget \
		--https-only \
		--max-redirect=0 \
		--no-proxy \
		--tries=1 \
		--timeout=30 \
		--quiet \
		--output-document="$download_file" \
		"$2" || die "cannot download $2"
	printf '%s\t%s\n' "$1" "$2" >> "$work_dir/sources"
}

# apk inside the bootstrap, trusting only the pinned key.
resolver_apk() {
	chroot "$bootstrap" /sbin/apk --arch "$ALPINE_ARCH" \
		--keys-dir /var/lib/ajo-lock/keys --no-logfile "$@"
}

resolver_root() {
	mkdir -p "$bootstrap$1" || die 'cannot create an APK resolver root'
	resolver_apk --root "$1" --no-network add --initdb \
		>> "$work_dir/apk.log" 2>&1 ||
		die_with_log 'cannot initialize APK resolver root' "$work_dir/apk.log"
}

# Capture one repository's signed index, alone, so its cache file is known.
lock_index() {
	index_cache=/var/lib/ajo-lock/cache-$1
	index_list=/var/lib/ajo-lock/repositories-$1
	index_solver=/var/lib/ajo-lock/solver-$1
	mkdir -p "$bootstrap$index_cache" ||
		die 'cannot prepare an APK index capture'
	printf '%s\n' "$branch_url/$1" > "$bootstrap$index_list" ||
		die 'cannot prepare an APK index capture'
	resolver_root "$index_solver"
	resolver_apk --cache-dir "$index_cache" --repositories-file "$index_list" \
		--root "$index_solver" update >> "$work_dir/apk.log" 2>&1 ||
		die_with_log "cannot capture $1 APK index" "$work_dir/apk.log"
	set -- "$1" "$bootstrap$index_cache"/APKINDEX.*.tar.gz
	[ "$#" -eq 2 ] && [ -f "$2" ] ||
		die "APK resolver did not produce one $1 index"
	resolver_apk verify "$index_cache/${2##*/}" >> "$work_dir/apk.log" 2>&1 ||
		die "$1 APK index signature is invalid"
	index_name=$1/$ALPINE_ARCH/APKINDEX.tar.gz
	mkdir -p "$staged/${index_name%/*}" || die 'cannot stage APK index'
	cp "$2" "$staged/$index_name" || die 'cannot stage APK index'
	cp "$2" "$bootstrap/var/lib/ajo-lock/cache/" || die 'cannot stage APK index'
	printf '%s\t%s\n' "$index_name" "$branch_url/$index_name" \
		>> "$work_dir/sources"
}

# Fetch the profile roots' closure from the captured indexes.
lock_packages() {
	package_output=/var/lib/ajo-lock/packages
	mkdir -p "$bootstrap$package_output" ||
		die 'cannot prepare the Alpine package closure'
	resolver_root /var/lib/ajo-lock/solver-fetch
	# Root names come from the provider profile.
	# shellcheck disable=SC2086
	resolver_apk --cache-dir /var/lib/ajo-lock/cache \
		--repositories-file /var/lib/ajo-lock/repositories \
		--root /var/lib/ajo-lock/solver-fetch \
		fetch --from repositories --recursive \
		--output "$package_output" --url $AJO_INPUT_ROOTS \
		> "$work_dir/package-urls" 2>> "$work_dir/apk.log" ||
		die_with_log 'cannot fetch the Alpine package closure' \
			"$work_dir/apk.log"
	set --
	while IFS= read -r package_url; do
		# The URL names a staged path and a lock row: one plain file name in
		# a locked repository.
		package_file=${package_url##*/}
		case $package_url in
			"$branch_url/main/$ALPINE_ARCH/$package_file") ;;
			"$branch_url/community/$ALPINE_ARCH/$package_file") ;;
			*) package_file= ;;
		esac
		case $package_file in
			*[!A-Za-z0-9._+@~-]*) package_file= ;;
		esac
		case $package_file in
			[A-Za-z0-9]*.apk) ;;
			*) die "APK resolver returned an unexpected URL: $package_url" ;;
		esac
		package_name=${package_url#"$branch_url"/}
		mkdir -p "$staged/${package_name%/*}" ||
			die 'cannot stage the Alpine package closure'
		cp "$bootstrap$package_output/$package_file" \
			"$staged/$package_name" ||
			die "APK resolver did not download $package_name"
		printf '%s\t%s\n' "$package_name" "$package_url" \
			>> "$work_dir/sources"
		set -- "$@" "$package_output/${package_url##*/}"
	done < "$work_dir/package-urls"
	[ "$#" -gt 0 ] || die 'APK resolver produced an empty package closure'
	resolver_apk verify "$@" >> "$work_dir/apk.log" 2>&1 ||
		die_with_log 'Alpine package signature is invalid' "$work_dir/apk.log"
}

lock_inputs() {
	require wget
	case $ALPINE_MIRROR in
		https://*) ;;
		*) die 'Alpine mirror must use HTTPS' ;;
	esac
	branch_url=$ALPINE_MIRROR/v$ALPINE_BRANCH
	release_url=$branch_url/releases/$ALPINE_ARCH/$base_file
	apk_key=keys/$ALPINE_APK_KEY_FILE
	staged=$work_dir/inputs
	: > "$work_dir/sources"
	: > "$work_dir/apk.log"
	download "$base_file" "$release_url"
	download "$base_file.asc" "$release_url.asc"
	download ncopa.asc "$ALPINE_RELEASE_KEY_URL"
	download "$apk_key" "$ALPINE_APK_KEY_URL"
	[ "$(sha256_file "$staged/ncopa.asc")" = "$ALPINE_RELEASE_KEY_SHA256" ] ||
		die 'downloaded Alpine release key is not the reviewed key'
	[ "$(sha256_file "$staged/$apk_key")" = "$ALPINE_APK_KEY_SHA256" ] ||
		die 'downloaded Alpine APK key is not the reviewed key'
	verify_release_signature "$staged"

	extract_base "$staged/$base_file"
	cat /etc/resolv.conf > "$bootstrap/etc/resolv.conf" ||
		die 'cannot prepare bootstrap DNS configuration'
	mkdir -p "$bootstrap/var/lib/ajo-lock/keys" \
		"$bootstrap/var/lib/ajo-lock/cache" ||
		die 'cannot prepare APK trust root'
	cp "$staged/$apk_key" "$bootstrap/var/lib/ajo-lock/keys/" ||
		die 'cannot prepare APK trust root'
	lock_index main
	lock_index community
	printf '%s\n' "$branch_url/main" "$branch_url/community" \
		> "$bootstrap/var/lib/ajo-lock/repositories" ||
		die 'cannot prepare the APK repositories'
	# Resolve with the newest apk-tools, the toolchain materialize reproduces.
	resolver_apk --cache-dir /var/lib/ajo-lock/cache \
		--repositories-file /var/lib/ajo-lock/repositories \
		add --upgrade apk-tools >> "$work_dir/apk.log" 2>&1 ||
		die_with_log 'cannot upgrade bootstrap apk-tools' "$work_dir/apk.log"
	lock_packages

	tab=$(printf '\t')
	while IFS="$tab" read -r name url; do
		sha=$(sha256_file "$staged/$name")
		size=$(stat -c '%s' "$staged/$name") || die "cannot measure $name"
		printf '%s\t%s\t%s\t%s\n' "$name" "$sha" "$size" "$url"
	done < "$work_dir/sources" > "$work_dir/rows"
	LC_ALL=C sort "$work_dir/rows" > "$work_dir/inputs.lock" ||
		die 'cannot sort the inputs lock'
	while IFS="$tab" read -r name sha _size _url; do
		# The cache persists between runs. The rename replaces a stale file or
		# link, but mv would move the object into a directory, or into the
		# directory a link names.
		[ -f "$cache_dir/$sha" ] || [ ! -e "$cache_dir/$sha" ] ||
			die "cached input path is unsafe: $name"
		cache_temp=$(mktemp "$cache_dir/.ajo-input.XXXXXX") ||
			die 'cannot create an input cache temporary'
		{
			cp "$staged/$name" "$cache_temp" && chmod 0444 "$cache_temp" &&
				mv -f "$cache_temp" "$cache_dir/$sha"
		} || die "cannot cache $name"
		cache_temp=
	done < "$work_dir/inputs.lock"
	lock_temp=$(mktemp "${lock_file%/*}/.inputs.lock.XXXXXX") ||
		die 'cannot create inputs lock temporary'
	{
		cp "$work_dir/inputs.lock" "$lock_temp" && chmod 0644 "$lock_temp" &&
			mv -f "$lock_temp" "$lock_file"
	} || die 'cannot publish inputs lock'
	lock_temp=
}
