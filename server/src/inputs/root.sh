#!/bin/sh
# Private inputs module: verify the locked inputs and install them into a root.
# The lock has one row per input: name, SHA-256, size and URL, tab-separated.
# A name is the input's path in the staged mirror.
# shellcheck disable=SC2154

# The root comes from the command line: one exact, empty mount that only root
# can write to, since root then writes into it and follows paths there.
validate_materialization_root() {
	[ -d "$target" ] &&
		[ "$(CDPATH='' cd -- "$target" && pwd -P)" = "$target" ] ||
		die 'materialization root must be a canonical directory'
	case $(stat -c '%u:%a' "$target") in
		0:700 | 0:755) ;;
		*)
			die 'materialization root must be owned by root with mode 0700 or 0755'
			;;
	esac
	awk -v target="$target" '
		$5 == target { matches++ }
		END { exit matches != 1 }
	' /proc/self/mountinfo ||
		die 'materialization root must be one exact mount'
	for target_entry in "$target"/* "$target"/.[!.]* "$target"/..?*; do
		[ -e "$target_entry" ] || [ -L "$target_entry" ] || continue
		[ "$target_entry" = "$target/lost+found" ] && [ -d "$target_entry" ] &&
			[ ! -L "$target_entry" ] &&
			[ "$(stat -c '%u:%a' "$target_entry")" = 0:700 ] && continue
		die 'materialization root must be empty except for lost+found'
	done
}

# Extract the verified minirootfs into $bootstrap; no member may leave it.
extract_base() {
	tar -tzf "$1" > "$work_dir/base.list" ||
		die 'cannot inspect Alpine minirootfs'
	awk -F '/' '
		/^\// { invalid = 1 }
		{
			for (component = 1; component <= NF; component++)
				if ($component == "..")
					invalid = 1
		}
		END { exit invalid }
	' "$work_dir/base.list" ||
		die 'Alpine minirootfs contains an unsafe path'
	bootstrap=$work_dir/bootstrap
	mkdir "$bootstrap" || die 'cannot create the bootstrap root'
	tar -xzf "$1" -C "$bootstrap" || die 'cannot extract Alpine minirootfs'
	# Root runs this apk from the host, through the bootstrap's loader.
	[ -f "$bootstrap/sbin/apk" ] && [ ! -L "$bootstrap/sbin/apk" ] &&
		[ -x "$bootstrap/sbin/apk" ] ||
		die 'signed minirootfs does not contain apk'
}

# Print the version of the one package file the lock pins for a package name.
locked_version() {
	awk -F '\t' -v name="$1" '
		$1 ~ /[.]apk$/ {
			file = $1
			sub(/.*\//, "", file)
			sub(/[.]apk$/, "", file)
			package = file
			sub(/-[^-]+-[^-]+$/, "", package)
			if (package == name) {
				count++
				version = substr(file, length(package) + 2)
			}
		}
		END {
			if (count != 1)
				exit 1
			print version
		}
	' "$lock_file"
}

# Bind the lock to inputs.conf and the profile, and pin each root's version.
# Every name becomes a path under the staged mirror and every digest a cache
# path, so each row is checked here, before root copies anything. The only key
# row is the APK key inputs.conf pins: apk trusts every file in the keys dir.
# The release key row carries the bytes inputs.conf pins.
check_lock() {
	lock_problem=$(awk -F '\t' -v base="$base_file" \
		-v key="keys/$ALPINE_APK_KEY_FILE" -v key_sha="$ALPINE_APK_KEY_SHA256" \
		-v release_sha="$ALPINE_RELEASE_KEY_SHA256" '
		function refuse(reason) {
			problem = reason
			exit 1
		}
		{
			if (NF != 4 || length($2) != 64 || $2 ~ /[^0-9a-f]/ ||
				$3 !~ /^[0-9]+$/ || $4 == "")
				refuse("inputs lock has a malformed row: " NR)
			path = "/" $1 "/"
			if (path ~ /\/\// || path ~ /\/[.][.]?\//)
				refuse("inputs lock names an unsafe path: " $1)
			if (seen[$1]++)
				refuse("inputs lock names an input twice: " $1)
			if ($1 == base)
				base_found = 1
			if ($1 ~ /^keys\//) {
				if ($1 != key || $2 != key_sha)
					refuse("inputs lock does not pin the reviewed APK key")
				key_found = 1
			}
			if ($1 == "ncopa.asc") {
				if ($2 != release_sha)
					refuse("inputs lock does not pin the reviewed release key")
				release_found = 1
			}
		}
		END {
			if (problem == "" && !base_found)
				problem = "inputs lock does not pin " base
			if (problem == "" && !release_found)
				problem = "inputs lock does not pin the reviewed release key"
			if (problem == "" && !key_found)
				problem = "inputs lock does not pin the reviewed APK key"
			if (problem != "") {
				print problem
				exit 1
			}
		}
	' "$lock_file") || die "$lock_problem"
	root_constraints=
	for root_name in $AJO_INPUT_ROOTS; do
		root_version=$(locked_version "$root_name") ||
			die "inputs lock does not pin one $root_name package"
		root_constraints="$root_constraints $root_name=$root_version"
	done
}

# Copy every locked input out of the cache, then check the copy, so nothing
# reads bytes other than the ones whose size and digest matched.
stage_inputs() {
	staged=$work_dir/inputs
	tab=$(printf '\t')
	while IFS="$tab" read -r name sha size _url || [ -n "$name" ]; do
		staged_file=$staged/$name
		mkdir -p "${staged_file%/*}" || die 'cannot stage the locked inputs'
		# A link or special file could block or fill the work directory.
		if [ ! -f "$cache_dir/$sha" ] || [ -L "$cache_dir/$sha" ] ||
			! cp "$cache_dir/$sha" "$staged_file" 2>/dev/null
		then
			die "cached input is unavailable: $name"
		fi
		[ "$(stat -c '%s' "$staged_file")" = "$size" ] ||
			die "cached input size does not match the lock: $name"
		[ "$(sha256_file "$staged_file")" = "$sha" ] ||
			die "cached input digest does not match the lock: $name"
	done < "$lock_file"
}

# Check the minirootfs signature against the release key pinned by fingerprint.
verify_release_signature() {
	gpg_home=$work_dir/gnupg
	mkdir -m 0700 "$gpg_home" || die 'cannot create the GPG work directory'
	gpg --no-options --no-autostart --batch --homedir "$gpg_home" \
		--import "$1/ncopa.asc" > "$work_dir/gpg.log" 2>&1 ||
		die_with_log 'cannot import the Alpine release key' "$work_dir/gpg.log"
	gpg --no-options --no-autostart --batch --homedir "$gpg_home" \
		--status-fd 1 --verify "$1/$base_file.asc" "$1/$base_file" \
		> "$work_dir/gpg.status" 2>> "$work_dir/gpg.log" ||
		die_with_log 'Alpine minirootfs signature is invalid' "$work_dir/gpg.log"
	grep -Fq "[GNUPG:] VALIDSIG $ALPINE_RELEASE_KEY_FINGERPRINT " \
		"$work_dir/gpg.status" ||
		die 'Alpine minirootfs signature has an unexpected signer'
}

read_apk_version() {
	apk_version=$(chroot "$1" /sbin/apk --version) || return 1
	apk_version=${apk_version#apk-tools }
	printf '%s\n' "${apk_version%%,*}"
}

# The minirootfs may carry an older apk-tools than the lock; install with the
# locked one.
reproduce_locked_toolchain() {
	toolchain_version=$(locked_version apk-tools) ||
		die 'inputs lock does not pin one apk-tools package'
	bootstrap_version=$(read_apk_version "$bootstrap") ||
		die 'cannot inspect bootstrap apk-tools'
	[ "$bootstrap_version" != "$toolchain_version" ] || return 0
	# The mirror holds exactly the locked packages, so resolving apk-tools
	# offline reproduces the locked toolchain and its split-out runtime.
	if ! chroot "$bootstrap" /sbin/apk \
		--keys-dir /var/lib/ajo-inputs/keys \
		--no-cache \
		--no-logfile \
		--no-network \
		--repositories-file /var/lib/ajo-inputs/repositories-chroot \
		add --upgrade apk-tools \
		> "$work_dir/apk-toolchain.log" 2>&1
	then
		die_with_log 'cannot reproduce locked APK toolchain' \
			"$work_dir/apk-toolchain.log"
	fi
	bootstrap_version=$(read_apk_version "$bootstrap") ||
		die 'cannot inspect reproduced apk-tools'
	[ "$bootstrap_version" = "$toolchain_version" ] ||
		die 'reproduced APK toolchain version does not match the lock'
}

# Install the locked roots offline into $target, or into a scratch root when
# only verifying.
materialize_locked_root() {
	check_lock
	stage_inputs
	verify_release_signature "$staged"
	extract_base "$staged/$base_file"
	mirror=$bootstrap/var/lib/ajo-inputs
	mv "$staged" "$mirror" || die 'cannot place the locked input mirror'
	printf 'file://%s\n' "$mirror/main" "$mirror/community" \
		> "$mirror/repositories"
	# The same mirror named from inside the bootstrap, for chrooted calls.
	printf 'file:///var/lib/ajo-inputs/%s\n' main community \
		> "$mirror/repositories-chroot"

	tab=$(printf '\t')
	set --
	while IFS="$tab" read -r name _sha _size _url || [ -n "$name" ]; do
		case $name in
			*.apk | */APKINDEX.tar.gz)
				set -- "$@" "/var/lib/ajo-inputs/$name"
				;;
		esac
	done < "$lock_file"
	chroot "$bootstrap" /sbin/apk --keys-dir /var/lib/ajo-inputs/keys \
		--no-logfile verify "$@" > "$work_dir/apk-verify.log" 2>&1 ||
		die_with_log 'Alpine index or package signature is invalid' \
			"$work_dir/apk-verify.log"
	reproduce_locked_toolchain

	if [ -z "$target" ]; then
		target=$bootstrap/var/lib/ajo-target
		mkdir "$target"
	fi
	# Package triggers run with the pinned key already trusted.
	mkdir -p "$target/etc/apk/keys" ||
		die 'cannot prepare APK key for package triggers'
	{
		cp "$mirror/keys/$ALPINE_APK_KEY_FILE" "$target/etc/apk/keys/" &&
			chmod 0444 "$target/etc/apk/keys/$ALPINE_APK_KEY_FILE"
	} || die 'cannot prepare APK key for package triggers'
	# Root constraints are name=version words derived from the lock.
	# shellcheck disable=SC2086
	if ! "$bootstrap/lib/ld-musl-$ALPINE_ARCH.so.1" \
		--library-path "$bootstrap/lib:$bootstrap/usr/lib" \
		"$bootstrap/sbin/apk" \
		--arch "$ALPINE_ARCH" \
		--keys-dir "$mirror/keys" \
		--no-cache \
		--no-logfile \
		--no-network \
		--repositories-file "$mirror/repositories" \
		--root "$target" \
		add --initdb $root_constraints \
		> "$work_dir/apk-install.log" 2>&1
	then
		die_with_log 'cannot materialize locked Alpine packages' \
			"$work_dir/apk-install.log"
	fi
	narrow_apk_trust
	check_materialized_root
}

# alpine-keys installs every Alpine key; the image trusts only the pinned one.
# Package scripts ran in $target, and root removes files there from the host,
# so the keys directory must be a real directory and each entry a regular file.
narrow_apk_trust() {
	apk_keys=$target/etc/apk/keys
	[ -d "$apk_keys" ] && [ ! -L "$apk_keys" ] ||
		die 'materialized APK trust directory is invalid'
	for installed_key in "$apk_keys"/* "$apk_keys"/.[!.]* "$apk_keys"/..?*; do
		[ -e "$installed_key" ] || [ -L "$installed_key" ] || continue
		[ -f "$installed_key" ] && [ ! -L "$installed_key" ] ||
			die 'materialized APK trust entry is invalid'
		[ "$installed_key" = "$apk_keys/$ALPINE_APK_KEY_FILE" ] ||
			rm -f -- "$installed_key" ||
			die 'cannot narrow the materialized APK trust set'
	done
}

# The package scripts and triggers ran, and the installed set is the lock's.
check_materialized_root() {
	[ "$(cat "$target/etc/alpine-release")" = "$ALPINE_RELEASE" ] ||
		die 'materialized Alpine release is invalid'
	grep -Eq '^nginx:[^:]*:[0-9]+:[0-9]+:' "$target/etc/passwd" ||
		die 'nginx package script did not create its account'
	[ -f "$target/boot/initramfs-virt" ] ||
		die 'linux package trigger did not create initramfs'
	# The guest trusts for updates exactly the APK key inputs.conf pins.
	apk_keys=$target/etc/apk/keys
	pinned_key=$apk_keys/$ALPINE_APK_KEY_FILE
	for installed_key in "$apk_keys"/* "$apk_keys"/.[!.]* "$apk_keys"/..?*; do
		[ -e "$installed_key" ] || [ -L "$installed_key" ] || continue
		[ "$installed_key" = "$pinned_key" ] ||
			die 'materialized APK trust set is not the pinned key'
	done
	[ -f "$pinned_key" ] && [ ! -L "$pinned_key" ] &&
		[ "$(sha256_file "$pinned_key")" = "$ALPINE_APK_KEY_SHA256" ] ||
		die 'materialized APK trust set is not the pinned key'
	apk_packages "$target/lib/apk/db/installed" \
		> "$work_dir/installed-packages" ||
		die 'cannot inspect installed APK inventory'
	packages_match_lock "$work_dir/installed-packages" "$lock_file" ||
		die 'installed APK inventory does not match the lock'
}
