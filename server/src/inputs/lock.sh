#!/bin/sh
# Private inputs module; shares the command's validated context.
# shellcheck disable=SC2154
download_blob() {
	download_url=$1
	download_path=$2
	case $download_url in
		https://*) ;;
		*) die 'refusing a non-HTTPS input URL' ;;
	esac
	[ ! -e "$download_path" ] && [ ! -L "$download_path" ] ||
		die 'download destination already exists'
	if ! wget \
		--https-only \
		--max-redirect=0 \
		--no-proxy \
		--tries=1 \
		--timeout=30 \
		--quiet \
		--output-document="$download_path" \
		"$download_url"; then
		die 'cannot download an Alpine input'
	fi
	[ -f "$download_path" ] && [ ! -L "$download_path" ] &&
		[ -s "$download_path" ] ||
		die 'downloaded Alpine input is invalid'
}

stage_release_inputs() {
	release_stage=$work_dir/staging/release
	key_stage=$work_dir/staging/keys
	mkdir "$release_stage" "$key_stage"
	base_file=alpine-minirootfs-$ALPINE_RELEASE-$ALPINE_ARCH.tar.gz
	release_dir=$ALPINE_MIRROR/v$ALPINE_BRANCH/releases/$ALPINE_ARCH

	download_blob "$release_dir/$base_file" "$release_stage/$base_file"
	download_blob "$release_dir/$base_file.sha256" \
		"$release_stage/$base_file.sha256"
	download_blob "$release_dir/$base_file.sha512" \
		"$release_stage/$base_file.sha512"
	download_blob "$release_dir/$base_file.asc" \
		"$release_stage/$base_file.asc"
	download_blob "$ALPINE_RELEASE_KEY_URL" "$key_stage/ncopa.asc"
	download_blob "$ALPINE_APK_KEY_URL" \
		"$key_stage/$ALPINE_APK_KEY_FILE"

	[ "$(sha256_file "$key_stage/ncopa.asc")" = \
		"$ALPINE_RELEASE_KEY_SHA256" ] ||
		die 'downloaded Alpine release key is not the reviewed key'
	[ "$(sha256_file "$key_stage/$ALPINE_APK_KEY_FILE")" = \
		"$ALPINE_APK_KEY_SHA256" ] ||
		die 'downloaded Alpine APK key is not the reviewed key'
	verify_release_files \
		"$release_stage/$base_file" \
		"$release_stage/$base_file.asc" \
		"$release_stage/$base_file.sha256" \
		"$release_stage/$base_file.sha512" \
		"$key_stage/ncopa.asc" \
		"$base_file"

	bootstrap_root=$work_dir/bootstrap
	extract_base_file "$release_stage/$base_file" "$bootstrap_root"
	[ -f /etc/resolv.conf ] ||
		die 'builder DNS configuration is unavailable'
	cat /etc/resolv.conf > "$bootstrap_root/etc/resolv.conf" ||
		die 'cannot prepare bootstrap DNS configuration'
	embedded_apk_key=$bootstrap_root/etc/apk/keys/$ALPINE_APK_KEY_FILE
	[ -f "$embedded_apk_key" ] && [ ! -L "$embedded_apk_key" ] ||
		die 'signed minirootfs does not contain the reviewed APK key'
	cmp -s "$embedded_apk_key" "$key_stage/$ALPINE_APK_KEY_FILE" ||
		die 'signed minirootfs APK key differs from reviewed provenance'
}

initialize_solver_root() {
	solver_path=$1
	mkdir -p "$bootstrap_root$solver_path"
	if ! chroot "$bootstrap_root" /sbin/apk \
		--root "$solver_path" \
		--no-logfile \
		--no-network \
		add --initdb >>"$work_dir/apk-lock.log" 2>&1; then
		die_with_log \
			'cannot initialize APK resolver root' \
			"$work_dir/apk-lock.log"
	fi
}

stage_repository_index() {
	repository_name=$1
	lock_stage=/var/lib/ajo-lock
	repository_cache=$lock_stage/cache-$repository_name
	repository_solver=$lock_stage/solver-$repository_name
	repository_list=$lock_stage/repositories-$repository_name
	repository_url=$ALPINE_MIRROR/v$ALPINE_BRANCH/$repository_name
	mkdir -p \
		"$bootstrap_root$repository_cache" \
		"$work_dir/staging/repositories/$repository_name"
	printf '%s\n' "$repository_url" \
		> "$bootstrap_root$repository_list"
	initialize_solver_root "$repository_solver"

	if ! chroot "$bootstrap_root" /sbin/apk \
		--arch "$ALPINE_ARCH" \
		--cache-dir "$repository_cache" \
		--keys-dir /var/lib/ajo-lock/keys \
		--no-logfile \
		--network \
		--repositories-file "$repository_list" \
		--root "$repository_solver" \
		update >>"$work_dir/apk-lock.log" 2>&1; then
		die_with_log \
			"cannot capture $repository_name APK index" \
			"$work_dir/apk-lock.log"
	fi

	repository_index=
	for index_candidate in \
		"$bootstrap_root$repository_cache"/APKINDEX.*.tar.gz
	do
		[ -f "$index_candidate" ] || continue
		[ -z "$repository_index" ] ||
			die 'APK resolver produced multiple repository indexes'
		repository_index=$index_candidate
	done
	[ -n "$repository_index" ] ||
		die 'APK resolver did not produce a repository index'
	cp "$repository_index" \
		"$work_dir/staging/repositories/$repository_name/APKINDEX.tar.gz" ||
		die 'cannot stage APK index'
	chmod 0444 \
		"$work_dir/staging/repositories/$repository_name/APKINDEX.tar.gz"
	chroot "$bootstrap_root" /sbin/apk \
		--keys-dir /var/lib/ajo-lock/keys \
		--no-logfile verify \
		"$repository_cache/${repository_index##*/}" \
		>>"$work_dir/apk-lock.log" 2>&1 ||
		die "$repository_name APK index signature is invalid"
}

prepare_lock_repositories() {
	lock_stage=/var/lib/ajo-lock
	combined_cache=$lock_stage/cache-combined
	remote_repositories=$lock_stage/repositories
	mkdir -p "$bootstrap_root$combined_cache"

	for repository_name in main community; do
		repository_cache=$bootstrap_root$lock_stage/cache-$repository_name
		for index_candidate in "$repository_cache"/APKINDEX.*.tar.gz; do
			[ -f "$index_candidate" ] || continue
			index_name=${index_candidate##*/}
			[ ! -e "$bootstrap_root$combined_cache/$index_name" ] ||
				die 'repository index cache identity collided'
			cp "$index_candidate" \
				"$bootstrap_root$combined_cache/$index_name" ||
				die 'cannot combine repository indexes'
		done
	done
	printf '%s\n' \
		"$ALPINE_MIRROR/v$ALPINE_BRANCH/main" \
		"$ALPINE_MIRROR/v$ALPINE_BRANCH/community" \
		> "$bootstrap_root$remote_repositories"
}

read_repository_apk_version() {
	repository_index=$work_dir/staging/repositories/main/APKINDEX.tar.gz
	repository_contents=$work_dir/main.APKINDEX
	tar -xOzf "$repository_index" APKINDEX \
		>"$repository_contents" 2>"$work_dir/repository-tar.log" ||
		die 'cannot inspect verified main APK index'
	awk -v arch="$ALPINE_ARCH" '
		BEGIN {
			RS = ""
			FS = "\n"
		}
		{
			name = version = package_arch = ""
			names = versions = arches = 0
			for (line = 1; line <= NF; line++) {
				if ($line ~ /^P:/) {
					names++
					name = substr($line, 3)
				} else if ($line ~ /^V:/) {
					versions++
					version = substr($line, 3)
				} else if ($line ~ /^A:/) {
					arches++
					package_arch = substr($line, 3)
				}
			}
			if (name != "apk-tools")
				next
			matches++
			if (names != 1 || versions != 1 || arches != 1 ||
			    version !~ /^[[:graph:]]+$/ || package_arch != arch)
				invalid = 1
			matched_version = version
		}
		END {
			if (invalid || matches != 1)
				exit 1
			print matched_version
		}
	' "$repository_contents" ||
		die 'verified main APK index has invalid apk-tools metadata'
}

upgrade_bootstrap_toolchain() {
	tab=$(printf '\t')
	bootstrap_version=$(
		read_apk_version "$bootstrap_root" \
			"$work_dir/bootstrap-apk-version.txt"
	) || die 'cannot inspect bootstrap apk-tools'
	case $bootstrap_version in
		3.*) ;;
		*) die 'signed bootstrap does not use apk-tools v3' ;;
	esac
	repository_apk_version=$(read_repository_apk_version)
	if [ "$bootstrap_version" = "$repository_apk_version" ]; then
		return 0
	fi

	lock_stage=/var/lib/ajo-lock
	toolchain_solver=$lock_stage/solver-toolchain
	mkdir -p "$bootstrap_root$combined_cache"
	initialize_solver_root "$toolchain_solver"
	if ! chroot "$bootstrap_root" /sbin/apk \
		--arch "$ALPINE_ARCH" \
		--cache-dir "$combined_cache" \
		--keys-dir /var/lib/ajo-lock/keys \
		--no-logfile \
		--network \
		--repositories-file "$remote_repositories" \
		--root "$toolchain_solver" \
		fetch --from repositories --recursive \
		--output "$combined_cache" --url \
		apk-tools \
		>"$work_dir/toolchain-url.txt" \
		2>>"$work_dir/apk-lock.log"
	then
		die_with_log \
			'cannot fetch repository apk-tools' \
			"$work_dir/apk-lock.log"
	fi
	# apk-tools carries its own runtime split out, so every member is fetched
	# into the cache, signature-checked, and inspected before the offline
	# repository resolve can install anything.
	main_prefix=$ALPINE_MIRROR/v$ALPINE_BRANCH/main/$ALPINE_ARCH/
	community_prefix=$ALPINE_MIRROR/v$ALPINE_BRANCH/community/$ALPINE_ARCH/
	[ -s "$work_dir/toolchain-url.txt" ] ||
		die 'APK resolver produced an empty apk-tools closure'
	awk -v main="$main_prefix" -v community="$community_prefix" '
		{
			if (index($0, main) == 1)
				filename = substr($0, length(main) + 1)
			else if (index($0, community) == 1)
				filename = substr($0, length(community) + 1)
			else {
				invalid = 1
				next
			}
			if (filename !~ /^[A-Za-z0-9][A-Za-z0-9._+@~-]*[.]apk$/ ||
			    index(filename, "..") || seen[filename]++)
				invalid = 1
			else
				print filename
		}
		END { exit invalid || !NR }
	' "$work_dir/toolchain-url.txt" > "$work_dir/toolchain-files.txt" ||
		die 'APK resolver returned an invalid apk-tools closure URL'

	toolchain_matches=0
	toolchain_count=0
	while IFS= read -r toolchain_file; do
		toolchain_count=$((toolchain_count + 1))
		toolchain_package=$bootstrap_root$combined_cache/$toolchain_file
		[ -f "$toolchain_package" ] && [ ! -L "$toolchain_package" ] ||
			die 'APK resolver did not download an apk-tools closure member'
		chroot "$bootstrap_root" /sbin/apk \
			--keys-dir /var/lib/ajo-lock/keys \
			--no-logfile verify \
			"$combined_cache/$toolchain_file" \
			>>"$work_dir/apk-lock.log" 2>&1 ||
			die 'repository apk-tools package signature is invalid'
		toolchain_metadata=$(parse_package_info "$toolchain_package")
		case $toolchain_metadata in
			"apk-tools${tab}"*)
				[ "$toolchain_metadata" = \
					"apk-tools${tab}${repository_apk_version}${tab}${ALPINE_ARCH}" ] ||
					die 'verified repository apk-tools metadata is invalid'
				toolchain_matches=$((toolchain_matches + 1))
				;;
		esac
	done < "$work_dir/toolchain-files.txt"
	[ "$toolchain_matches" -eq 1 ] ||
		die 'apk-tools is not exactly once in its own closure'

	cached_toolchain_count=0
	for toolchain_package in "$bootstrap_root$combined_cache"/*.apk; do
		[ -e "$toolchain_package" ] || continue
		[ -f "$toolchain_package" ] && [ ! -L "$toolchain_package" ] ||
			die 'APK resolver created an unsafe apk-tools cache member'
		cached_toolchain_count=$((cached_toolchain_count + 1))
	done
	[ "$cached_toolchain_count" -eq "$toolchain_count" ] ||
		die 'APK resolver cache differs from the apk-tools closure'

	# Resolving the name preserves repository identity, which a package path
	# does not: apk refuses a non-repository package outright. Masking the
	# network here would leave apk with no repository at all and it would
	# report success having done nothing, so the repositories stay reachable
	# and the members it installs are the ones verified above.
	if ! chroot "$bootstrap_root" /sbin/apk \
		--arch "$ALPINE_ARCH" \
		--cache-dir "$combined_cache" \
		--keys-dir /var/lib/ajo-lock/keys \
		--no-logfile \
		--network \
		--repositories-file "$remote_repositories" \
		add --upgrade apk-tools \
		>"$work_dir/apk-toolchain-install.log" 2>&1
	then
		die_with_log \
			'cannot upgrade bootstrap apk-tools' \
			"$work_dir/apk-toolchain-install.log"
	fi
	bootstrap_version=$(
		read_apk_version "$bootstrap_root" \
			"$work_dir/bootstrap-apk-version.txt"
	) || die 'cannot inspect upgraded bootstrap apk-tools'
	[ "$bootstrap_version" = "$repository_apk_version" ] ||
		die 'upgraded bootstrap apk-tools differs from the verified repository'
	[ -x "$bootstrap_root/sbin/apk" ] &&
		[ ! -L "$bootstrap_root/sbin/apk" ] ||
		die 'upgraded bootstrap does not contain apk'
}

parse_package_info() {
	package_path=$1
	package_info=$work_dir/package.PKGINFO
	tar -xOzf "$package_path" .PKGINFO \
		>"$package_info" 2>"$work_dir/package-tar.log" ||
		die 'cannot inspect downloaded Alpine package'
	awk '
		/^pkgname = / {
			if (++names == 1)
				name = substr($0, 11)
		}
		/^pkgver = / {
			if (++versions == 1)
				version = substr($0, 10)
		}
		/^arch = / {
			if (++arches == 1)
				arch = substr($0, 8)
		}
		END {
			if (names != 1 || versions != 1 || arches != 1 ||
			    name !~ /^[[:graph:]]+$/ ||
			    version !~ /^[[:graph:]]+$/ ||
			    (arch != "x86_64" && arch != "noarch"))
				exit 1
			printf "%s\t%s\t%s\n", name, version, arch
		}
	' "$package_info" ||
		die 'downloaded Alpine package metadata is invalid'
}

stage_packages() {
	lock_stage=/var/lib/ajo-lock
	fetch_solver=$lock_stage/solver-fetch
	package_output=$lock_stage/packages
	mkdir -p \
		"$bootstrap_root$package_output" \
		"$work_dir/staging/packages"
	initialize_solver_root "$fetch_solver"

	root_arguments=
	while IFS= read -r requested_root; do
		root_arguments="$root_arguments $requested_root"
	done < "$work_dir/expected-roots"
	[ -n "$root_arguments" ] ||
		die 'package root set is empty'
	# Root names are fixed in inputs.conf and validated after lock generation.
	# shellcheck disable=SC2086
	if ! chroot "$bootstrap_root" /sbin/apk \
		--arch "$ALPINE_ARCH" \
		--cache-dir "$combined_cache" \
		--keys-dir /var/lib/ajo-lock/keys \
		--no-logfile \
		--network \
		--repositories-file "$remote_repositories" \
		--root "$fetch_solver" \
		fetch --from repositories --recursive \
		--output "$package_output" --url \
		$root_arguments >"$work_dir/package-urls.txt" \
		2>>"$work_dir/apk-lock.log"; then
		die_with_log \
			'cannot fetch the Alpine package closure' \
			"$work_dir/apk-lock.log"
	fi
	[ -s "$work_dir/package-urls.txt" ] ||
		die 'APK resolver produced an empty package closure'

	main_prefix=$ALPINE_MIRROR/v$ALPINE_BRANCH/main/$ALPINE_ARCH/
	community_prefix=$ALPINE_MIRROR/v$ALPINE_BRANCH/community/$ALPINE_ARCH/
	awk -v main="$main_prefix" -v community="$community_prefix" '
		BEGIN { OFS = "\t" }
		{
			if (index($0, main) == 1) {
				repository = "main"
				filename = substr($0, length(main) + 1)
			} else if (index($0, community) == 1) {
				repository = "community"
				filename = substr($0, length(community) + 1)
			} else {
				invalid = 1
				next
			}
			if (filename !~ /^[A-Za-z0-9][A-Za-z0-9._+@~-]*[.]apk$/ ||
			    index(filename, "..") || seen[filename]++)
				invalid = 1
			else
				print repository, filename, $0
		}
		END { exit invalid }
	' "$work_dir/package-urls.txt" |
		LC_ALL=C sort > "$work_dir/package-plan.tsv" ||
		die 'APK resolver returned an invalid package URL'

	: > "$work_dir/staged-packages.tsv"
	tab=$(printf '\t')
	package_plan_count=0
	while IFS="$tab" read -r package_repo package_file package_url; do
		package_plan_count=$((package_plan_count + 1))
		package_path=$bootstrap_root$package_output/$package_file
		[ -f "$package_path" ] && [ ! -L "$package_path" ] ||
			die 'APK resolver did not download a planned package'
		package_metadata=$(parse_package_info "$package_path")
		package_name=$(printf '%s\n' "$package_metadata" |
			awk -F '\t' '{ print $1 }')
		package_version=$(printf '%s\n' "$package_metadata" |
			awk -F '\t' '{ print $2 }')
		package_payload_arch=$(printf '%s\n' "$package_metadata" |
			awk -F '\t' '{ print $3 }')
		case $package_payload_arch in
			x86_64|noarch) ;;
			*) die 'downloaded Alpine package architecture is invalid' ;;
		esac
		package_sha=$(sha256_file "$package_path")
		package_size=$(file_size "$package_path")
		chroot "$bootstrap_root" /sbin/apk \
			--keys-dir /var/lib/ajo-lock/keys \
			--no-logfile verify \
			"$package_output/$package_file" \
			>>"$work_dir/apk-lock.log" 2>&1 ||
			die 'downloaded Alpine package signature is invalid'
		cp "$package_path" "$work_dir/staging/packages/$package_file" ||
			die 'cannot stage Alpine package'
		chmod 0444 "$work_dir/staging/packages/$package_file"
		printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
			"$package_repo" \
			"$package_name" \
			"$package_version" \
			"$package_payload_arch" \
			"$package_file" \
			"$package_url" \
			"$package_sha" \
			"$package_size" \
			>> "$work_dir/staged-packages.tsv"
	done < "$work_dir/package-plan.tsv"
	[ "$package_plan_count" -gt 0 ] ||
		die 'APK resolver produced no package plan'

	downloaded_count=0
	for package_path in "$bootstrap_root$package_output"/*; do
		[ -e "$package_path" ] || continue
		[ -f "$package_path" ] && [ ! -L "$package_path" ] ||
			die 'APK resolver created an unexpected output'
		case $package_path in
			*.apk) ;;
			*) die 'APK resolver created a non-package output' ;;
		esac
		downloaded_count=$((downloaded_count + 1))
	done
	[ "$downloaded_count" -eq "$package_plan_count" ] ||
		die 'APK resolver package count differs from its URL plan'

	LC_ALL=C sort -t "$tab" -k 1,1 -k 2,2 \
		"$work_dir/staged-packages.tsv" \
		> "$work_dir/packages.tsv"
	awk -F '\t' '
		++names[$2] != 1 { invalid = 1 }
		END { exit invalid }
	' "$work_dir/packages.tsv" ||
		die 'APK resolver selected multiple versions of a package'
}

derive_locked_roots() {
	awk -F '\t' '
		BEGIN { OFS = "\t" }
		FILENAME == ARGV[1] {
			version[$2] = $3
			next
		}
		{
			if (!($1 in version)) {
				invalid = 1
				next
			}
			print $1, version[$1]
		}
		END { exit invalid }
	' "$work_dir/packages.tsv" "$work_dir/expected-roots" \
		> "$work_dir/roots.tsv" ||
		die 'APK closure does not contain every requested root'
}

store_candidate_blobs() {
	tab=$(printf '\t')
	while IFS="$tab" read -r blob_kind blob_name blob_file blob_sha blob_size
	do
		case $blob_kind:$blob_name in
			base:minirootfs)
				blob_source=$work_dir/staging/release/$blob_file
				;;
			checksum:*)
				blob_source=$work_dir/staging/release/$blob_file
				;;
			signature:minirootfs)
				blob_source=$work_dir/staging/release/$blob_file
				;;
			trust:apk)
				blob_source=$work_dir/staging/keys/$blob_file
				;;
			trust:release)
				blob_source=$work_dir/staging/keys/$blob_file
				;;
			repository:*)
				blob_source=$work_dir/staging/repositories/$blob_name/$blob_file
				;;
			package:*)
				blob_source=$work_dir/staging/packages/$blob_file
				;;
			*) die 'candidate lock contains an unknown blob' ;;
		esac
		store_blob "$blob_source" \
			"$blob_kind" "$blob_name" "$blob_file" \
			"$blob_sha" "$blob_size"
	done < "$work_dir/state/blobs.tsv"
}

publish_lock() {
	lock_parent=${lock_file%/*}
	lock_name=${lock_file##*/}
	[ -n "$lock_parent" ] && [ -n "$lock_name" ] ||
		die 'inputs lock destination is invalid'
	[ -d "$lock_parent" ] && [ ! -L "$lock_parent" ] ||
		die 'inputs lock parent is unavailable'
	[ ! -L "$lock_file" ] ||
		die 'inputs lock destination must not be a symbolic link'
	if [ -e "$lock_file" ]; then
		[ -f "$lock_file" ] ||
			die 'inputs lock destination is not a regular file'
		if cmp -s "$candidate_lock" "$lock_file"; then
			return 0
		fi
	fi

	lock_temp=$(mktemp "$lock_parent/.inputs.lock.XXXXXX") ||
		die 'cannot create inputs lock temporary'
	cp "$candidate_lock" "$lock_temp" ||
		die 'cannot stage inputs lock'
	chmod 0644 "$lock_temp" ||
		die 'cannot protect inputs lock'
	mv -f "$lock_temp" "$lock_file" ||
		die 'cannot publish inputs lock'
	lock_temp=
}

lock_inputs() {
	[ "$(id -u)" -eq 0 ] ||
		die 'root privileges are required to lock Alpine inputs'
	: > "$work_dir/apk-lock.log"
	stage_release_inputs
	mkdir -p "$bootstrap_root/var/lib/ajo-lock/keys"
	cp "$work_dir/staging/keys/$ALPINE_APK_KEY_FILE" \
		"$bootstrap_root/var/lib/ajo-lock/keys/$ALPINE_APK_KEY_FILE" ||
		die 'cannot prepare APK trust root'
	chmod 0444 \
		"$bootstrap_root/var/lib/ajo-lock/keys/$ALPINE_APK_KEY_FILE"
	mkdir -p "$work_dir/staging/repositories"
	stage_repository_index main
	stage_repository_index community
	prepare_lock_repositories
	upgrade_bootstrap_toolchain
	stage_packages
	derive_locked_roots
	write_candidate_lock

	published_lock_file=$lock_file
	lock_file=$candidate_lock
	validate_lock
	store_candidate_blobs
	verify_cached_blobs
	verify_release_artifacts
	materialize_locked_root
	# Result consumed by the inputs command.
	# shellcheck disable=SC2034
	lock_digest=$(sha256_file "$candidate_lock")
	lock_file=$published_lock_file
	publish_lock
	if [ ! -f "$lock_file" ] || [ -L "$lock_file" ] ||
		! cmp -s "$candidate_lock" "$lock_file"
	then
		die 'published inputs lock changed'
	fi
}
