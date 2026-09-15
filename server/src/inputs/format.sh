#!/bin/sh
# Private inputs module; shares the command's validated context.
# shellcheck disable=SC2154
validate_lock() {
	[ -f "$lock_file" ] && [ ! -L "$lock_file" ] ||
		die 'inputs lock is unavailable'
	case $lock_file in
		/*) ;;
		*) die 'inputs lock path must be absolute' ;;
	esac

	base_file=alpine-minirootfs-$ALPINE_RELEASE-$ALPINE_ARCH.tar.gz
	release_dir=$ALPINE_MIRROR/v$ALPINE_BRANCH/releases/$ALPINE_ARCH
	if ! awk -F '\t' \
		-v state="$work_dir/state" \
		-v expected_roots="$work_dir/expected-roots" \
		-v target="$input_target" \
		-v release="$ALPINE_RELEASE" \
		-v branch="$ALPINE_BRANCH" \
		-v arch="$ALPINE_ARCH" \
		-v mirror="$ALPINE_MIRROR" \
		-v base_file="$base_file" \
		-v base_sha="$ALPINE_BASE_SHA256" \
		-v base_size="$ALPINE_BASE_SIZE" \
		-v release_dir="$release_dir" \
		-v release_key_url="$ALPINE_RELEASE_KEY_URL" \
		-v release_key_fingerprint="$ALPINE_RELEASE_KEY_FINGERPRINT" \
		-v release_key_sha="$ALPINE_RELEASE_KEY_SHA256" \
		-v apk_key_url="$ALPINE_APK_KEY_URL" \
		-v apk_key_file="$ALPINE_APK_KEY_FILE" \
		-v apk_key_id="$ALPINE_APK_KEY_ID" \
		-v apk_key_sha="$ALPINE_APK_KEY_SHA256" '
		function invalid() {
			bad = 1
		}
		function is_sha(value) {
			return length(value) == 64 && value ~ /^[0-9a-f]+$/
		}
		function is_size(value) {
			return value ~ /^(0|[1-9][0-9]*)$/
		}
		function is_value(value) {
			return value != "" && value ~ /^[[:graph:]]+$/
		}
		function is_file(value) {
			return value ~ /^[A-Za-z0-9][A-Za-z0-9._+@~-]*$/ &&
				index(value, "..") == 0
		}
		function rank(type) {
			if (type == "format") return 1
			if (type == "target") return 2
			if (type == "base") return 3
			if (type == "checksum") return 4
			if (type == "signature") return 5
			if (type == "trust") return 6
			if (type == "repository") return 7
			if (type == "root") return 8
			if (type == "package") return 9
			if (type == "toolchain") return 10
			return 0
		}
		function order(type, current_rank) {
			current_rank = rank(type)
			if (!current_rank || current_rank < last_rank ||
			    (current_rank == last_rank && $0 <= last_line))
				invalid()
			last_rank = current_rank
			last_line = $0
		}
		function blob(kind, name, file, sha, size) {
			print kind, name, file, sha, size > state "/blobs.tsv"
		}
		BEGIN {
			OFS = "\t"
			while ((getline expected < expected_roots) > 0)
				expected_root[expected] = 1
			close(expected_roots)
		}
		{
			if ($0 == "" || index($0, "\r"))
				invalid()
			order($1)
		}
		$1 == "format" {
			if (NF != 2 || $2 != "ajo.inputs.lock/v1" || ++formats != 1)
				invalid()
			next
		}
		$1 == "target" {
			if (NF != 6 || $2 != target || $3 != "alpine" ||
			    $4 != release || $5 != branch || $6 != arch ||
			    ++targets != 1)
				invalid()
			next
		}
		$1 == "base" {
			if (NF != 6 || $2 != base_file ||
			    $3 != release_dir "/" base_file ||
			    $4 != base_sha || $5 != base_size ||
			    $6 != "sha256" || ++bases != 1)
				invalid()
			print $2, $3, $4, $5 > state "/base.tsv"
			blob("base", "minirootfs", $2, $4, $5)
			next
		}
		$1 == "checksum" {
			if (NF != 7 || ($2 != "sha256" && $2 != "sha512") ||
			    $3 != base_file "." $2 ||
			    $4 != release_dir "/" $3 || !is_sha($5) ||
			    !is_size($6) || $7 != "sha256" ||
			    ++checksum[$2] != 1)
				invalid()
			print $2, $3, $4, $5, $6 > state "/checksums.tsv"
			blob("checksum", $2, $3, $5, $6)
			next
		}
		$1 == "signature" {
			if (NF != 6 || $2 != base_file ".asc" ||
			    $3 != release_dir "/" $2 || !is_sha($4) ||
			    !is_size($5) || $6 != "sha256" ||
			    ++signatures != 1)
				invalid()
			print $2, $3, $4, $5 > state "/signature.tsv"
			blob("signature", "minirootfs", $2, $4, $5)
			next
		}
		$1 == "trust" {
			if (NF != 8 || ($2 != "apk" && $2 != "release") ||
			    !is_file($4) || !is_value($5) || !is_sha($6) ||
			    !is_size($7) || $8 != "sha256" || ++trust[$2] != 1)
				invalid()
			if ($2 == "apk" &&
			    ($3 != apk_key_id || $4 != apk_key_file ||
			     $5 != apk_key_url || $6 != apk_key_sha))
				invalid()
			if ($2 == "release" &&
			    ($3 != release_key_fingerprint || $4 != "ncopa.asc" ||
			     $5 != release_key_url || $6 != release_key_sha))
				invalid()
			print $2, $3, $4, $5, $6, $7 > state "/trust.tsv"
			blob("trust", $2, $4, $6, $7)
			next
		}
		$1 == "repository" {
			if (NF != 8 || ($2 != "main" && $2 != "community") ||
			    $3 != mirror "/v" branch "/" $2 "/" arch ||
			    $4 != "APKINDEX.tar.gz" || !is_sha($5) ||
			    !is_size($6) || $7 != apk_key_id ||
			    $8 != "sha256" || ++repository[$2] != 1)
				invalid()
			print $2, $3, $4, $5, $6, $7 > state "/repositories.tsv"
			blob("repository", $2, $4, $5, $6)
			next
		}
		$1 == "root" {
			if (NF != 3 || !is_value($2) || !is_value($3) ||
			    !($2 in expected_root) || ++root[$2] != 1)
				invalid()
			root_version[$2] = $3
			print $2, $3 > state "/roots.tsv"
			next
		}
		$1 == "package" {
			if (NF != 10 || ($2 != "main" && $2 != "community") ||
			    !is_value($3) || !is_value($4) ||
			    ($5 != arch && $5 != "noarch") ||
			    !is_file($6) ||
			    $7 != mirror "/v" branch "/" $2 "/" arch "/" $6 ||
			    !is_sha($8) || !is_size($9) || $10 != "sha256" ||
			    ++package_identity[$3 SUBSEP $4 SUBSEP $5] != 1 ||
			    ++package_name[$3] != 1)
				invalid()
			package_version[$3] = $4
			print $2, $3, $4, $5, $6, $7, $8, $9 \
				> state "/packages.tsv"
			blob("package", $2 ":" $3, $6, $8, $9)
			next
		}
		$1 == "toolchain" {
			if (NF != 6 || $2 != "apk-tools" || !is_value($3) ||
			    $4 != arch || !is_sha($5) || $6 != "sha256" ||
			    ++toolchains != 1)
				invalid()
			toolchain_version = $3
			print $2, $3, $4, $5 > state "/toolchain.tsv"
			next
		}
		{
			invalid()
		}
		END {
			if (formats != 1 || targets != 1 || bases != 1 ||
			    checksum["sha256"] != 1 || checksum["sha512"] != 1 ||
			    signatures != 1 || trust["apk"] != 1 ||
			    trust["release"] != 1 || repository["main"] != 1 ||
			    repository["community"] != 1 || toolchains != 1)
				invalid()
			for (name in expected_root) {
				if (root[name] != 1 ||
				    package_version[name] != root_version[name])
					invalid()
			}
			for (name in root)
				if (!(name in expected_root))
					invalid()
			if (package_version["apk-tools"] != toolchain_version)
				invalid()
			exit bad ? 1 : 0
		}
	' "$lock_file" >"$work_dir/lock-validation.log" 2>&1; then
		die 'inputs lock is invalid'
	fi
}

write_candidate_lock() {
	candidate_lock=$work_dir/inputs.lock
	release_stage=$work_dir/staging/release
	key_stage=$work_dir/staging/keys
	tab=$(printf '\t')
	base_file=alpine-minirootfs-$ALPINE_RELEASE-$ALPINE_ARCH.tar.gz
	release_dir=$ALPINE_MIRROR/v$ALPINE_BRANCH/releases/$ALPINE_ARCH

	base_signature_sha=$(sha256_file "$release_stage/$base_file.asc")
	base_signature_size=$(file_size "$release_stage/$base_file.asc")
	checksum256_sha=$(sha256_file "$release_stage/$base_file.sha256")
	checksum256_size=$(file_size "$release_stage/$base_file.sha256")
	checksum512_sha=$(sha256_file "$release_stage/$base_file.sha512")
	checksum512_size=$(file_size "$release_stage/$base_file.sha512")
	release_key_size=$(file_size "$key_stage/ncopa.asc")
	apk_key_size=$(file_size "$key_stage/$ALPINE_APK_KEY_FILE")

	bootstrap_version=$(
		read_apk_version "$bootstrap_root" \
			"$work_dir/bootstrap-apk-version.txt"
	) || die 'cannot inspect bootstrap apk-tools'
	case $bootstrap_version in
		3.*) ;;
		*) die 'bootstrap does not use apk-tools v3' ;;
	esac
	bootstrap_sha=$(sha256_file "$bootstrap_root/sbin/apk")
	locked_apk_version=$(awk -F '\t' '$2 == "apk-tools" { print $3 }' \
		"$work_dir/packages.tsv")
	[ "$locked_apk_version" = "$bootstrap_version" ] ||
		die 'resolved apk-tools package differs from the APK toolchain'

	{
		printf 'format\tajo.inputs.lock/v1\n'
		printf 'target\t%s\talpine\t%s\t%s\t%s\n' \
			"$input_target" "$ALPINE_RELEASE" "$ALPINE_BRANCH" "$ALPINE_ARCH"
		printf 'base\t%s\t%s\t%s\t%s\tsha256\n' \
			"$base_file" \
			"$release_dir/$base_file" \
			"$ALPINE_BASE_SHA256" \
			"$ALPINE_BASE_SIZE"
		printf 'checksum\tsha256\t%s.sha256\t%s.sha256\t%s\t%s\tsha256\n' \
			"$base_file" \
			"$release_dir/$base_file" \
			"$checksum256_sha" \
			"$checksum256_size"
		printf 'checksum\tsha512\t%s.sha512\t%s.sha512\t%s\t%s\tsha256\n' \
			"$base_file" \
			"$release_dir/$base_file" \
			"$checksum512_sha" \
			"$checksum512_size"
		printf 'signature\t%s.asc\t%s.asc\t%s\t%s\tsha256\n' \
			"$base_file" \
			"$release_dir/$base_file" \
			"$base_signature_sha" \
			"$base_signature_size"
		printf 'trust\tapk\t%s\t%s\t%s\t%s\t%s\tsha256\n' \
			"$ALPINE_APK_KEY_ID" \
			"$ALPINE_APK_KEY_FILE" \
			"$ALPINE_APK_KEY_URL" \
			"$ALPINE_APK_KEY_SHA256" \
			"$apk_key_size"
		printf 'trust\trelease\t%s\tncopa.asc\t%s\t%s\t%s\tsha256\n' \
			"$ALPINE_RELEASE_KEY_FINGERPRINT" \
			"$ALPINE_RELEASE_KEY_URL" \
			"$ALPINE_RELEASE_KEY_SHA256" \
			"$release_key_size"
		for repository_name in community main; do
			repository_path=$work_dir/staging/repositories/$repository_name/APKINDEX.tar.gz
			printf 'repository\t%s\t%s\tAPKINDEX.tar.gz\t%s\t%s\t%s\tsha256\n' \
				"$repository_name" \
				"$ALPINE_MIRROR/v$ALPINE_BRANCH/$repository_name/$ALPINE_ARCH" \
				"$(sha256_file "$repository_path")" \
				"$(file_size "$repository_path")" \
				"$ALPINE_APK_KEY_ID"
		done
		while IFS="$tab" read -r root_name root_version; do
			printf 'root\t%s\t%s\n' "$root_name" "$root_version"
		done < "$work_dir/roots.tsv"
		while IFS="$tab" read -r package_repo package_name package_version \
			package_arch package_file package_url package_sha package_size
		do
			printf 'package\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\tsha256\n' \
				"$package_repo" \
				"$package_name" \
				"$package_version" \
				"$package_arch" \
				"$package_file" \
				"$package_url" \
				"$package_sha" \
				"$package_size"
		done < "$work_dir/packages.tsv"
		printf 'toolchain\tapk-tools\t%s\t%s\t%s\tsha256\n' \
			"$bootstrap_version" "$ALPINE_ARCH" "$bootstrap_sha"
	} > "$candidate_lock"
}
