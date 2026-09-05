#!/bin/sh
# Private inputs module; shares the command's validated context.
# shellcheck disable=SC2154
validate_materialization_root_path() {
	case $materialization_root in
		/*) ;;
		*) die 'materialization root must be absolute' ;;
	esac
	[ "$materialization_root" != / ] ||
		die 'materialization root must not be the filesystem root'
	case $materialization_root in
		*[!A-Za-z0-9_./-]*)
			die 'materialization root contains unsupported characters'
			;;
	esac
}

validate_materialization_root() {
	validate_materialization_root_path
	[ "$(id -u)" -eq 0 ] ||
		die 'root privileges are required to materialize Alpine inputs'
	[ -d "$materialization_root" ] ||
		die 'materialization root is unavailable'
	[ ! -L "$materialization_root" ] ||
		die 'materialization root must not be a symbolic link'

	materialization_resolved=$(
		CDPATH='' cd -- "$materialization_root" && pwd -P
	) || die 'cannot resolve materialization root'
	[ "$materialization_resolved" = "$materialization_root" ] ||
		die 'materialization root must be canonical'

	materialization_component=$materialization_root
	while [ "$materialization_component" != / ]; do
		[ ! -L "$materialization_component" ] ||
			die 'materialization root contains a symbolic link'
		materialization_component=${materialization_component%/*}
		[ -n "$materialization_component" ] ||
			materialization_component=/
	done

	materialization_root_identity=$(
		stat -c '%d:%i:%u:%a:%F' "$materialization_root"
	) || die 'cannot inspect materialization root'
	IFS=: read -r materialization_device materialization_inode \
		materialization_owner materialization_mode materialization_type \
		materialization_extra <<EOF
$materialization_root_identity
EOF
	case "$materialization_device:$materialization_inode" in
		:*|*:|*:*:*|*[!0-9:]*) die 'materialization root identity is invalid' ;;
	esac
	[ "$materialization_owner" = 0 ] ||
		die 'materialization root must be owned by root'
	[ "$materialization_type" = directory ] &&
		[ -z "$materialization_extra" ] ||
		die 'materialization root identity is invalid'
	case $materialization_mode in
		700|755) ;;
		*) die 'materialization root must use mode 0700 or 0755' ;;
	esac

	case "$materialization_root/" in
		"$cache_dir/"*)
			die 'materialization root must be outside the input cache'
			;;
	esac
	case "$cache_dir/" in
		"$materialization_root/"*)
			die 'input cache must be outside the materialization root'
			;;
	esac

	[ -r /proc/self/mountinfo ] ||
		die 'cannot inspect materialization mounts'
	awk -v target="$materialization_root" '
		$5 == target { matches++ }
		END { exit matches == 1 ? 0 : 1 }
	' /proc/self/mountinfo ||
		die 'materialization root must be one exact mount'

	for materialization_entry in \
		"$materialization_root"/* \
		"$materialization_root"/.[!.]* \
		"$materialization_root"/..?*
	do
		[ -e "$materialization_entry" ] ||
			[ -L "$materialization_entry" ] ||
			continue
		if [ "$materialization_entry" = \
			"$materialization_root/lost+found" ] &&
			[ -d "$materialization_entry" ] &&
			[ ! -L "$materialization_entry" ] &&
			[ "$(stat -c '%u:%a' "$materialization_entry")" = 0:700 ]
		then
			continue
		fi
		die 'materialization root must be empty except for lost+found'
	done
}

verify_materialization_root_identity() {
	current_materialization_identity=$(
		stat -c '%d:%i:%u:%a:%F' "$materialization_root"
	) || die 'materialization root became unavailable'
	[ "$current_materialization_identity" = \
		"$materialization_root_identity" ] ||
		die 'materialization root identity changed'
	[ -d "$materialization_root" ] &&
		[ ! -L "$materialization_root" ] ||
		die 'materialization root identity changed'
	awk -v target="$materialization_root" '
		$5 == target { matches++ }
		END { exit matches == 1 ? 0 : 1 }
	' /proc/self/mountinfo ||
		die 'materialization root mount changed'
}

prepare_locked_repositories() {
	materialized_bootstrap=$1
	materialized_target=$2
	inputs_root=$materialized_bootstrap/var/lib/ajo-inputs
	mkdir -p \
		"$inputs_root/keys" \
		"$inputs_root/main/$ALPINE_ARCH" \
		"$inputs_root/community/$ALPINE_ARCH"

	apk_key_blob=$(locked_blob_path trust apk)
	cp "$apk_key_blob" "$inputs_root/keys/$ALPINE_APK_KEY_FILE" ||
		die 'cannot materialize Alpine APK key'
	chmod 0444 "$inputs_root/keys/$ALPINE_APK_KEY_FILE"
	mkdir -p "$materialized_target/etc/apk/keys"
	for existing_key in "$materialized_target/etc/apk/keys"/*; do
		[ -e "$existing_key" ] || continue
		[ -f "$existing_key" ] && [ ! -L "$existing_key" ] ||
			die 'materialized root contains an unsafe APK key entry'
		rm -f -- "$existing_key" ||
			die 'cannot narrow the materialized APK trust set'
	done
	cp "$apk_key_blob" \
		"$materialized_target/etc/apk/keys/$ALPINE_APK_KEY_FILE" ||
		die 'cannot prepare APK key for package triggers'
	chmod 0444 \
		"$materialized_target/etc/apk/keys/$ALPINE_APK_KEY_FILE"

	tab=$(printf '\t')
	while IFS="$tab" read -r repository_name repository_url \
		repository_file repository_sha repository_size repository_key
	do
		: "$repository_url" "$repository_sha" \
			"$repository_size" "$repository_key"
		repository_blob=$(locked_blob_path repository "$repository_name")
		cp "$repository_blob" \
			"$inputs_root/$repository_name/$ALPINE_ARCH/$repository_file" ||
			die 'cannot materialize APK index'
		chmod 0444 \
			"$inputs_root/$repository_name/$ALPINE_ARCH/$repository_file"
	done < "$work_dir/state/repositories.tsv"

	while IFS="$tab" read -r package_repo package_name _package_version \
		_package_arch package_file _package_url _package_sha _package_size
	do
		package_blob=$(locked_blob_path package "$package_repo:$package_name")
		cp "$package_blob" \
			"$inputs_root/$package_repo/$ALPINE_ARCH/$package_file" ||
			die 'cannot materialize Alpine package'
		chmod 0444 \
			"$inputs_root/$package_repo/$ALPINE_ARCH/$package_file"
	done < "$work_dir/state/packages.tsv"

	printf '%s\n' \
		"file://$inputs_root/main" \
		"file://$inputs_root/community" \
		> "$inputs_root/repositories"
	chmod 0444 "$inputs_root/repositories"
	# The same mirror named from inside the bootstrap, for the calls that
	# chroot into it rather than running through its loader.
	printf '%s\n' \
		'file:///var/lib/ajo-inputs/main' \
		'file:///var/lib/ajo-inputs/community' \
		> "$inputs_root/repositories-chroot"
	chmod 0444 "$inputs_root/repositories-chroot"
}

verify_apk_signatures() {
	materialized_bootstrap=$1
	: > "$work_dir/apk-verify.log"
	for repository_name in main community; do
		chroot "$materialized_bootstrap" /sbin/apk \
			--keys-dir /var/lib/ajo-inputs/keys \
			--no-logfile verify \
			"/var/lib/ajo-inputs/$repository_name/$ALPINE_ARCH/APKINDEX.tar.gz" \
			>>"$work_dir/apk-verify.log" 2>&1 ||
			die 'APK index signature is invalid'
	done

	tab=$(printf '\t')
	while IFS="$tab" read -r package_repo _package_name _package_version \
		_package_arch package_file _package_url _package_sha _package_size
	do
		chroot "$materialized_bootstrap" /sbin/apk \
			--keys-dir /var/lib/ajo-inputs/keys \
			--no-logfile verify \
			"/var/lib/ajo-inputs/$package_repo/$ALPINE_ARCH/$package_file" \
			>>"$work_dir/apk-verify.log" 2>&1 ||
			die 'Alpine package signature is invalid'
	done < "$work_dir/state/packages.tsv"
}

read_apk_version() {
	apk_root=$1
	apk_version_output=$2
	if ! chroot "$apk_root" /sbin/apk --version \
		>"$apk_version_output" 2>&1
	then
		return 1
	fi
	awk '
		NR == 1 {
			if ($1 != "apk-tools" || $2 !~ /,$/)
				invalid = 1
			version = $2
			sub(/,$/, "", version)
			if (version !~ /^[[:graph:]]+$/)
				invalid = 1
			next
		}
		{ invalid = 1 }
		END {
			if (invalid || NR != 1)
				exit 1
			print version
		}
	' "$apk_version_output"
}

install_locked_toolchain() {
	apk_root=$1
	apk_install_log=$2
	chroot "$apk_root" /sbin/apk \
		--keys-dir /var/lib/ajo-inputs/keys \
		--no-cache \
		--no-logfile \
		--no-network \
		--repositories-file /var/lib/ajo-inputs/repositories-chroot \
		add --upgrade apk-tools \
		>"$apk_install_log" 2>&1
}

reproduce_locked_toolchain() {
	materialized_bootstrap=$1
	tab=$(printf '\t')
	IFS="$tab" read -r toolchain_name toolchain_version toolchain_arch \
		toolchain_sha < "$work_dir/state/toolchain.tsv"
	: "$toolchain_sha"
	[ "$toolchain_name" = apk-tools ] &&
		[ "$toolchain_arch" = "$ALPINE_ARCH" ] ||
		die 'locked APK toolchain is invalid'
	bootstrap_version=$(
		read_apk_version "$materialized_bootstrap" \
			"$work_dir/bootstrap-apk-version.txt"
	) || die 'cannot inspect bootstrap apk-tools'
	if [ "$bootstrap_version" = "$toolchain_version" ]; then
		return 0
	fi

	# The locked packages are already staged and signature-verified as a local
	# mirror, and it holds exactly one version of each name: resolving
	# apk-tools against it can only reproduce the locked toolchain and its
	# split-out runtime, with no network reachable.
	awk -F '\t' '$2 == "apk-tools" { matches++ } END { exit matches == 1 ? 0 : 1 }' \
		"$work_dir/state/packages.tsv" ||
		die 'locked APK toolchain package is unavailable'
	if ! install_locked_toolchain \
		"$materialized_bootstrap" \
		"$work_dir/apk-toolchain-install.log"
	then
		die_with_log \
			'cannot reproduce locked APK toolchain' \
			"$work_dir/apk-toolchain-install.log"
	fi
	bootstrap_version=$(
		read_apk_version "$materialized_bootstrap" \
			"$work_dir/bootstrap-apk-version.txt"
	) || die 'cannot inspect reproduced apk-tools'
	[ "$bootstrap_version" = "$toolchain_version" ] ||
		die 'reproduced APK toolchain version does not match the lock'
}

validate_toolchain() {
	materialized_root=$1
	tab=$(printf '\t')
	IFS="$tab" read -r toolchain_name toolchain_version toolchain_arch \
		toolchain_sha < "$work_dir/state/toolchain.tsv"
	[ "$toolchain_name" = apk-tools ] &&
		[ "$toolchain_arch" = "$ALPINE_ARCH" ] ||
		die 'locked APK toolchain is invalid'
	[ "$(sha256_file "$materialized_root/sbin/apk")" = "$toolchain_sha" ] ||
		die 'APK binary does not match the lock'
	actual_apk_version=$(
		read_apk_version "$materialized_root" \
			"$work_dir/materialized-apk-version.txt"
	) || die 'cannot inspect APK version'
	[ "$actual_apk_version" = "$toolchain_version" ] ||
		die 'APK version does not match the lock'
	case $actual_apk_version in
		3.*) ;;
		*) die 'locked root does not use apk-tools v3' ;;
	esac
}

validate_installed_inventory() {
	materialized_root=$1
	installed_unsorted=$work_dir/installed.unsorted.tsv
	if ! awk '
		BEGIN {
			RS = ""
			FS = "\n"
			OFS = "\t"
		}
		{
			name = version = arch = ""
			for (line = 1; line <= NF; line++) {
				if ($line ~ /^P:/)
					name = substr($line, 3)
				else if ($line ~ /^V:/)
					version = substr($line, 3)
				else if ($line ~ /^A:/)
					arch = substr($line, 3)
			}
			if (!name || !version || !arch)
				invalid = 1
			else
				print name, version, arch
		}
		END { exit invalid }
	' "$materialized_root/lib/apk/db/installed" > "$installed_unsorted"
	then
		die 'cannot inspect installed APK inventory'
	fi
	LC_ALL=C sort "$installed_unsorted" > "$work_dir/installed.tsv" ||
		die 'cannot sort installed APK inventory'
	awk -F '\t' -v arch="$ALPINE_ARCH" '
		BEGIN { OFS = "\t" }
		{
			installed_arch = $4 == "noarch" ? arch : $4
			print $2, $3, installed_arch
		}
	' \
		"$work_dir/state/packages.tsv" |
		LC_ALL=C sort > "$work_dir/locked-inventory.tsv"
	cmp -s "$work_dir/locked-inventory.tsv" "$work_dir/installed.tsv" ||
		die 'installed APK inventory does not match the lock'
}

narrow_materialized_apk_trust() {
	materialized_root=$1
	materialized_keys=$materialized_root/etc/apk/keys
	[ -d "$materialized_keys" ] && [ ! -L "$materialized_keys" ] ||
		die 'materialized APK trust directory is invalid'
	for materialized_key in "$materialized_keys"/*; do
		[ -e "$materialized_key" ] || continue
		[ -f "$materialized_key" ] && [ ! -L "$materialized_key" ] ||
			die 'materialized APK trust entry is invalid'
		[ "$materialized_key" = \
			"$materialized_keys/$ALPINE_APK_KEY_FILE" ] &&
			continue
		rm -f -- "$materialized_key" ||
			die 'cannot narrow the materialized APK trust set'
	done
}

validate_materialized_root() {
	materialized_root=$1
	[ "$(cat "$materialized_root/etc/alpine-release")" = \
		"$ALPINE_RELEASE" ] ||
		die 'materialized Alpine release is invalid'
	grep -Fqx "VERSION_ID=$ALPINE_RELEASE" \
		"$materialized_root/etc/os-release" ||
		die 'materialized os-release is invalid'
	grep -Eq '^nginx:[^:]*:[0-9]+:[0-9]+:' \
		"$materialized_root/etc/passwd" ||
		die 'nginx package script did not create its account'
	[ -f "$materialized_root/boot/initramfs-virt" ] ||
		die 'linux package trigger did not create initramfs'
	for materialized_service in mdev syslog; do
		[ -f "$materialized_root/etc/init.d/$materialized_service" ] &&
			[ -x "$materialized_root/etc/init.d/$materialized_service" ] ||
			die "materialized $materialized_service service is unavailable"
	done
	chroot "$materialized_root" /bin/busybox --list |
		grep -Fqx flock ||
		die 'materialized BusyBox does not provide flock'
	materialized_keys=$materialized_root/etc/apk/keys
	[ -d "$materialized_keys" ] && [ ! -L "$materialized_keys" ] ||
		die 'materialized APK trust directory is invalid'
	materialized_key_count=0
	for materialized_key in "$materialized_keys"/*; do
		[ -e "$materialized_key" ] ||
			die 'materialized APK trust set is empty'
		[ -f "$materialized_key" ] && [ ! -L "$materialized_key" ] ||
			die 'materialized APK trust entry is invalid'
		[ "$materialized_key" = \
			"$materialized_keys/$ALPINE_APK_KEY_FILE" ] ||
			die 'materialized APK trust set contains an unexpected key'
		[ "$(sha256_file "$materialized_key")" = \
			"$ALPINE_APK_KEY_SHA256" ] ||
			die 'materialized APK trust key is invalid'
		materialized_key_count=$((materialized_key_count + 1))
	done
	[ "$materialized_key_count" -eq 1 ] ||
		die 'materialized APK trust set is invalid'
	validate_toolchain "$materialized_root"
	validate_installed_inventory "$materialized_root"
}

materialize_locked_root() {
	[ "$(id -u)" -eq 0 ] ||
		die 'root privileges are required to materialize Alpine inputs'
	materialized_bootstrap=$work_dir/materialized-bootstrap
	extract_verified_base "$materialized_bootstrap"
	if [ "$#" -eq 0 ]; then
		materialized_target=$materialized_bootstrap/var/lib/ajo-target
		mkdir "$materialized_target"
	elif [ "$#" -eq 1 ]; then
		materialized_target=$1
		verify_materialization_root_identity
	else
		die 'invalid materialization target'
	fi
	prepare_locked_repositories \
		"$materialized_bootstrap" \
		"$materialized_target"
	verify_apk_signatures "$materialized_bootstrap"
	reproduce_locked_toolchain "$materialized_bootstrap"
	validate_toolchain "$materialized_bootstrap"
	bootstrap_loader=$materialized_bootstrap/lib/ld-musl-x86_64.so.1
	[ -x "$bootstrap_loader" ] ||
		die 'signed minirootfs does not contain the musl loader'

	root_constraints=
	tab=$(printf '\t')
	while IFS="$tab" read -r root_name root_version; do
		root_constraints="$root_constraints $root_name=$root_version"
	done < "$work_dir/state/roots.tsv"
	[ -n "$root_constraints" ] ||
		die 'locked package root set is empty'
	# Root names and versions were parsed from the canonical lock grammar.
	# shellcheck disable=SC2086
	if ! "$bootstrap_loader" \
		--library-path \
		"$materialized_bootstrap/lib:$materialized_bootstrap/usr/lib" \
		"$materialized_bootstrap/sbin/apk" \
		--arch "$ALPINE_ARCH" \
		--keys-dir "$inputs_root/keys" \
		--no-cache \
		--no-logfile \
		--no-network \
		--repositories-file "$inputs_root/repositories" \
		--root "$materialized_target" \
		add --initdb $root_constraints \
		>"$work_dir/apk-install.log" 2>&1; then
		die_with_log \
			'cannot materialize locked Alpine packages' \
			"$work_dir/apk-install.log"
	fi
	narrow_materialized_apk_trust "$materialized_target"
	validate_materialized_root "$materialized_target"
	[ "$#" -eq 0 ] || verify_materialization_root_identity
}
