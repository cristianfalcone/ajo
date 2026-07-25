#!/bin/sh
set -eu

LC_ALL=C
PATH=/usr/sbin:/usr/bin:/sbin:/bin
export LC_ALL PATH

carriage_return=$(printf '\r')
work_dir=

error() {
	printf '[ajo] [error] %s\n' "$*" >&2
}

reject() {
	error 'baseline artifact verification failed'
	exit 1
}

cleanup() {
	cleanup_status=$?
	trap - EXIT HUP INT TERM
	set +e
	case ${work_dir:-} in
		/tmp/ajo-baseline-verify.??????)
			rm -rf -- "$work_dir" || cleanup_status=1
			;;
		'') ;;
		*)
			error 'refusing to remove unexpected verifier state'
			cleanup_status=1
			;;
	esac
	exit "$cleanup_status"
}

sha256_file() {
	hash_line=$(sha256sum "$1" 2>/dev/null) || return 1
	hash_value=${hash_line%% *}
	[ "${#hash_value}" -eq 64 ] || return 1
	case $hash_value in
		*[!0-9a-f]*) return 1 ;;
	esac
	printf '%s\n' "$hash_value"
}

tsv_value() {
	input_file=$1
	input_key=$2
	awk -F '\t' -v key="$input_key" '
		$1 == key && NF == 2 {
			value = $2
			count++
		}
		END {
			if (count == 1) print value
			else exit 1
		}
	' "$input_file"
}

metric_value() {
	input_file=$1
	input_key=$2
	awk -F '\t' -v key="$input_key" '
		$1 == key && NF == 3 {
			value = $2
			count++
		}
		END {
			if (count == 1) print value
			else exit 1
		}
	' "$input_file"
}

release_value() {
	input_file=$1
	input_key=$2
	awk -F '=' -v key="$input_key" '
		$1 == key && NF == 2 {
			value = $2
			count++
		}
		END {
			if (count == 1) print value
			else exit 1
		}
	' "$input_file"
}

validate_image_manifest() {
	image_manifest=$1
	package_inventory=$2
	awk -F '\t' -v expected_host_contract_ready="$host_contract_ready" '
		BEGIN { OFS = "\t" }
		$1 == "nondeterministic_field" {
			if (NF != 2 || nondeterministic[$2]++)
				invalid = 1
			nondeterministic_count++
			next
		}
		$1 == "package" {
			package = $2 OFS $3 OFS $4
			if (NF != 4 ||
			    $2 !~ /^[A-Za-z0-9][A-Za-z0-9._+~-]*$/ ||
			    $3 !~ /^[[:graph:]]+$/ || $4 != "x86_64" ||
			    (package_rows && package <= previous_package))
				invalid = 1
			print package
			previous_package = package
			package_rows++
			next
		}
		{
			if (NF != 2 || field[$1]++)
				invalid = 1
			value[$1] = $2
		}
		END {
			if (value["format"] != "ajo.hostimage.manifest/v1" ||
			    value["profile"] != "digitalocean" ||
			    value["source_provenance"] != "archive-declared" ||
			    value["inputs_bundle"] != "inputs.bundle" ||
			    value["artifact"] != "image.qcow2.bz2" ||
			    value["host_contract_ready"] !=
			    expected_host_contract_ready ||
			    value["result"] != "pass" ||
			    value["equivalence_basis"] != \
			    "guest-visible-disk-bytes+rootfs_tree_sha256+extlinux_flags+manifest" ||
			    value["nondeterministic_scope"] != \
			    "qcow2-container+bzip2-representation" ||
			    value["rootfs_tree_scope"] != \
			    "gnu-tar-path-content-owner-mode-mtime-link-device-xattrs-acls" ||
			    length(value["builder_toolchain_sha256"]) != 64 ||
			    value["builder_toolchain_sha256"] !~ /^[0-9a-f]+$/ ||
			    nondeterministic_count != 3 ||
			    nondeterministic["artifact_size_bytes"] != 1 ||
			    nondeterministic["artifact_sha256"] != 1 ||
			    nondeterministic["artifact_sha512"] != 1 ||
			    package_rows == 0 ||
			    value["package_count"] !~ /^(0|[1-9][0-9]*)$/ ||
			    value["package_count"] != package_rows)
				invalid = 1
			exit invalid
		}
	' "$image_manifest" > "$package_inventory"
}

write_locked_package_inventory() {
	lock_file=$1
	package_inventory=$2
	unsorted_inventory=$work_dir/locked-packages.unsorted.tsv
	if ! awk -F '\t' '
		BEGIN { OFS = "\t" }
		$1 == "package" {
			arch = $5 == "noarch" ? "x86_64" : $5
			if (NF != 10 ||
			    ($2 != "main" && $2 != "community") ||
			    $3 !~ /^[A-Za-z0-9][A-Za-z0-9._+~-]*$/ ||
			    $4 !~ /^[[:graph:]]+$/ ||
			    ($5 != "x86_64" && $5 != "noarch") ||
			    $6 !~ /^[A-Za-z0-9][A-Za-z0-9._+@~-]*[.]apk$/ ||
			    $7 !~ /^[[:graph:]]+$/ ||
			    length($8) != 64 || $8 !~ /^[0-9a-f]+$/ ||
			    $9 !~ /^(0|[1-9][0-9]*)$/ || $10 != "sha256")
				invalid = 1
			else {
				print $3, $4, arch
				package_rows++
			}
		}
		END { exit invalid || package_rows == 0 }
	' "$lock_file" > "$unsorted_inventory"
	then
		return 1
	fi
	LC_ALL=C sort "$unsorted_inventory" > "$package_inventory" ||
		return 1
	awk '
		previous == $0 { duplicate = 1 }
		{ previous = $0 }
		END { exit duplicate || NR == 0 }
	' "$package_inventory"
}

normalize_manifest() {
	awk -F '\t' '
		BEGIN { OFS = "\t" }
		$1 == "artifact_size_bytes" ||
		$1 == "artifact_sha256" ||
		$1 == "artifact_sha512" {
			if (NF != 2) invalid = 1
			$2 = "<declared-nondeterminism>"
		}
		{ print }
		END { exit invalid }
	' "$1" > "$2"
}

validate_release_descriptor() {
	release_file=$1
	awk -F '=' '
		NR == 1 {
			if (NF != 2 || $1 != "schema" ||
			    $2 != "HostImageRelease/v1") invalid = 1
			next
		}
		NR == 2 {
			if (NF != 2 || $1 != "key_id" || $2 != "baseline")
				invalid = 1
			next
		}
		NR == 3 {
			if (NF != 2 || $1 != "trust_generation" || $2 != "1")
				invalid = 1
			next
		}
		NR >= 4 && NR <= 7 {
			expected[4] = "inputs_lock_sha256"
			expected[5] = "inputs_bundle_sha256"
			expected[6] = "manifest_sha256"
			expected[7] = "image_sha256"
			if (NF != 2 || $1 != expected[NR] ||
			    length($2) != 64 || $2 !~ /^[0-9a-f]+$/)
				invalid = 1
			next
		}
		{ invalid = 1 }
		END { exit invalid || NR != 7 }
	' "$release_file"
}

[ "$#" -eq 1 ] || {
	error 'usage: baseline-verify.sh DIR'
	exit 2
}
artifact_dir=$1
case $artifact_dir in
	*"
"*|*"$carriage_return"*) reject ;;
esac
[ -d "$artifact_dir" ] && [ ! -L "$artifact_dir" ] || reject

case $0 in
	*/*) script_dir=${0%/*} ;;
	*) script_dir=. ;;
esac
script_dir=$(CDPATH='' cd -- "$script_dir" && pwd -P) || reject
contract=$script_dir/baseline-contract.tsv
[ -f "$contract" ] && [ ! -L "$contract" ] || reject
for required_command in awk cmp mktemp rm sha256sum sort ssh-keygen; do
	command -v "$required_command" >/dev/null 2>&1 || {
		error "required command not found: $required_command"
		exit 1
	}
done

trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
umask 077
work_dir=$(mktemp -d /tmp/ajo-baseline-verify.XXXXXX) || reject
case $work_dir in
	/tmp/ajo-baseline-verify.??????) ;;
	*) reject ;;
esac

expected_files=$(awk -F '\t' '
	$1 == "file" {
		if (NF != 3 ||
		    ($2 != "required" && $2 != "control") ||
		    $3 !~ /^[a-z0-9][a-z0-9.-]*$/ ||
		    seen[$3]++)
			invalid = 1
		print $3
		count++
	}
	END { exit invalid || count == 0 }
' "$contract") || reject

expected_count=0
while IFS= read -r required_file || [ -n "$required_file" ]; do
	[ -n "$required_file" ] || continue
	[ -f "$artifact_dir/$required_file" ] &&
		[ -s "$artifact_dir/$required_file" ] &&
		[ ! -L "$artifact_dir/$required_file" ] || reject
	expected_count=$((expected_count + 1))
done <<EOF
$expected_files
EOF

actual_count=0
for artifact_entry in \
	"$artifact_dir"/* \
	"$artifact_dir"/.[!.]* \
	"$artifact_dir"/..?*
do
	[ -e "$artifact_entry" ] || [ -L "$artifact_entry" ] || continue
	[ -f "$artifact_entry" ] && [ ! -L "$artifact_entry" ] || reject
	artifact_name=${artifact_entry##*/}
	case "
$expected_files
" in
		*"
$artifact_name
"*) ;;
		*) reject ;;
	esac
	actual_count=$((actual_count + 1))
done
[ "$actual_count" -eq "$expected_count" ] || reject

contract_sha256=$(sha256_file "$contract") || reject
checksums_sha256=$(sha256_file "$artifact_dir/checksums.sha256") || reject

if ! awk -F '\t' \
	-v artifact_dir="$artifact_dir" \
	-v contract_sha256="$contract_sha256" \
	-v checksums_sha256="$checksums_sha256" '
	function is_hex(value, size) {
		return length(value) == size && value ~ /^[0-9a-f]+$/
	}

	function enum_contains(options, value,    count, item, row) {
		count = split(options, item, "|")
		for (row = 1; row <= count; row++)
			if (item[row] == value) return 1
		return 0
	}

	function read_tsv(path, expected) {
		for (item = 1; item <= 8; item++) cell[item] = ""
		status = getline record < path
		if (status != 1) {
			invalid = 1
			return 0
		}
		cell_count = split(record, cell, "\t")
		if (cell_count != expected) invalid = 1
		return 1
	}

	function finish_file(path) {
		status = getline record < path
		if (status != 0) invalid = 1
		close(path)
	}

	function validate_manifest(    path, row, key, value) {
		path = artifact_dir "/manifest.tsv"
		for (row = 1; row <= field_count; row++) {
			if (!read_tsv(path, 2)) {
				close(path)
				return
			}
			key = field_order[row]
			value = cell[2]
			if (cell[1] != key) invalid = 1
			if (field_type[key] == "literal" &&
			    value != field_constraint[key])
				invalid = 1
			if (field_type[key] == "enum" &&
			    !enum_contains(field_constraint[key], value))
				invalid = 1
			if (field_type[key] == "sha256" && !is_hex(value, 64))
				invalid = 1
			if (field_type[key] == "git_oid" &&
			    !((length(value) == 40 || length(value) == 64) &&
			    value ~ /^[0-9a-f]+$/))
				invalid = 1
			manifest_value[key] = value
		}
		finish_file(path)
		if (manifest_value["contract_sha256"] != contract_sha256 ||
		    length(manifest_value["source_commit"]) != \
		    length(manifest_value["source_tree"]))
			invalid = 1
	}

	function validate_metrics(    path, row, key) {
		path = artifact_dir "/metrics.tsv"
		if (!read_tsv(path, 2)) return
		if (cell[1] != "schema" || cell[2] != meta["metrics_schema"])
			invalid = 1
		if (!read_tsv(path, 3)) return
		if (cell[1] != "metric" || cell[2] != "value" ||
		    cell[3] != "unit")
			invalid = 1
		for (row = 1; row <= metric_count; row++) {
			if (!read_tsv(path, 3)) {
				close(path)
				return
			}
			key = metric_order[row]
			if (cell[1] != key || cell[2] !~ /^[0-9]+$/ ||
			    cell[3] != metric_unit[key])
				invalid = 1
			metric_actual[key] = cell[2]
		}
		finish_file(path)
	}

	function validate_budgets(    path, row, key, result) {
		path = artifact_dir "/budgets.tsv"
		if (!read_tsv(path, 2)) return
		if (cell[1] != "schema" || cell[2] != meta["budgets_schema"])
			invalid = 1
		if (!read_tsv(path, 6)) return
		if (cell[1] != "metric" || cell[2] != "enforcement" ||
		    cell[3] != "comparator" || cell[4] != "limit" ||
		    cell[5] != "actual" || cell[6] != "result")
			invalid = 1
		for (row = 1; row <= metric_count; row++) {
			if (!read_tsv(path, 6)) {
				close(path)
				return
			}
			key = metric_order[row]
			result = metric_comparator[key] == "le" \
				? (metric_actual[key] <= metric_limit[key] \
				? "pass" : "fail") \
				: (metric_actual[key] >= metric_limit[key] \
				? "pass" : "fail")
			if (cell[1] != key ||
			    cell[2] != metric_enforcement[key] ||
			    cell[3] != metric_comparator[key] ||
			    cell[4] != metric_limit[key] ||
			    cell[5] != metric_actual[key] ||
			    cell[6] != result ||
			    (metric_enforcement[key] == "hard" &&
			    cell[6] != "pass"))
				invalid = 1
		}
		if (!read_tsv(path, 2)) return
		if (cell[1] != "result" || cell[2] != "pass") invalid = 1
		finish_file(path)
	}

	function validate_checksums(    path, digest, marker, name) {
		path = artifact_dir "/checksums.sha256"
		while ((status = getline record < path) == 1) {
			digest = substr(record, 1, 64)
			marker = substr(record, 65, 2)
			name = substr(record, 67)
			if (!is_hex(digest, 64) ||
			    (marker != "  " && marker != " *") ||
			    file_mode[name] != "required" ||
			    name == "checksums.sha256" ||
			    checksum_seen[name]++)
				invalid = 1
		}
		if (status != 0) invalid = 1
		close(path)
		for (name in file_mode)
			if (file_mode[name] == "required" &&
			    name != "checksums.sha256" && !checksum_seen[name])
				invalid = 1
	}

	function validate_commit(    path) {
		path = artifact_dir "/commit.tsv"
		if (!read_tsv(path, 2)) return
		if (cell[1] != "schema" || cell[2] != meta["commit_schema"])
			invalid = 1
		if (!read_tsv(path, 2)) return
		if (cell[1] != "result" || cell[2] != "pass") invalid = 1
		if (!read_tsv(path, 2)) return
		if (cell[1] != "checksums_sha256" ||
		    cell[2] != checksums_sha256)
			invalid = 1
		finish_file(path)
	}

	BEGIN {
		meta_allowed["manifest_schema"] = 1
		meta_allowed["metrics_schema"] = 1
		meta_allowed["budgets_schema"] = 1
		meta_allowed["equivalence_schema"] = 1
		meta_allowed["commit_schema"] = 1
		meta_allowed["host_contract_ready"] = 1
	}

	NR == 1 {
		if (NF != 2 || $1 != "contract" ||
		    $2 != "ajo.baseline.contract.v2")
			invalid = 1
		next
	}

	$1 == "meta" {
		if (NF != 3 || !meta_allowed[$2] || meta_seen[$2]++ ||
		    $3 !~ /^[a-z][a-z0-9.-]*$/)
			invalid = 1
		else
			meta[$2] = $3
		next
	}

	$1 == "file" {
		if (NF != 3 ||
		    ($2 != "required" && $2 != "control") ||
		    $3 !~ /^[a-z0-9][a-z0-9.-]*$/ || file_seen[$3]++)
			invalid = 1
		else
			file_mode[$3] = $2
		next
	}

	$1 == "field" {
		if (NF != 4 || $2 !~ /^[a-z][a-z0-9_]*$/ ||
		    field_seen[$2]++ ||
		    ($3 != "literal" && $3 != "sha256" &&
		    $3 != "git_oid" && $3 != "enum") ||
		    (($3 == "sha256" || $3 == "git_oid") && $4 != "-") ||
		    (($3 == "literal" || $3 == "enum") && $4 == ""))
			invalid = 1
		else {
			field_order[++field_count] = $2
			field_type[$2] = $3
			field_constraint[$2] = $4
		}
		next
	}

	$1 == "metric" {
		if (NF != 7 || $2 !~ /^[a-z][a-z0-9_]*$/ ||
		    metric_seen[$2]++ || $3 != "uint" ||
		    $4 !~ /^[A-Za-z][A-Za-z0-9_]*$/ ||
		    ($5 != "hard" && $5 != "monitor") ||
		    ($6 != "le" && $6 != "ge") || $7 !~ /^[0-9]+$/)
			invalid = 1
		else {
			metric_order[++metric_count] = $2
			metric_unit[$2] = $4
			metric_enforcement[$2] = $5
			metric_comparator[$2] = $6
			metric_limit[$2] = $7
		}
		next
	}

	{ invalid = 1 }

	END {
		for (key in meta_allowed)
			if (meta_seen[key] != 1) invalid = 1
		if (file_mode["manifest.tsv"] != "required" ||
		    file_mode["metrics.tsv"] != "required" ||
		    file_mode["budgets.tsv"] != "required" ||
		    file_mode["equivalence.tsv"] != "required" ||
		    file_mode["checksums.sha256"] != "required" ||
		    file_mode["commit.tsv"] != "control" ||
		    field_count == 0 || metric_count == 0 ||
		    !is_hex(contract_sha256, 64) ||
		    !is_hex(checksums_sha256, 64))
			invalid = 1
		if (field_constraint["schema"] != meta["manifest_schema"])
			invalid = 1
		validate_manifest()
		validate_metrics()
		validate_budgets()
		validate_checksums()
		validate_commit()
		exit invalid
	}
' "$contract"
then
	reject
fi

(
	CDPATH='' cd -- "$artifact_dir"
	sha256sum -c checksums.sha256 >/dev/null 2>&1
) || reject

equivalence_schema=$(awk -F '\t' '
	$1 == "meta" && $2 == "equivalence_schema" { print $3 }
' "$contract") || reject
host_contract_ready=$(awk -F '\t' '
	$1 == "meta" && $2 == "host_contract_ready" { print $3 }
' "$contract") || reject
[ "$host_contract_ready" = true ] || reject
awk -F '\t' -v schema="$equivalence_schema" '
	NR == 1 {
		if (NF != 2 || $1 != "schema" || $2 != schema) invalid = 1
		next
	}
	NR == 2 {
		if (NF != 2 || $1 != "release_leaf" ||
		    $2 !~ /^ajo-digitalocean-[a-z0-9]+$/) invalid = 1
		next
	}
	NR == 3 {
		if (NF != 2 || $1 != "inputs_lock" ||
		    $2 != "byte-identical") invalid = 1
		next
	}
	NR == 4 {
		if (NF != 2 || $1 != "inputs_bundle" ||
		    $2 != "byte-identical") invalid = 1
		next
	}
	NR == 5 {
		if (NF != 2 || $1 != "artifact" ||
		    ($2 != "byte-identical" && $2 != "not-byte-identical"))
			invalid = 1
		artifact = $2
		next
	}
	NR == 6 {
		if (NF != 2 || $1 != "manifest" ||
		    ($2 != "byte-identical" &&
		    $2 != "declared-differences-only"))
			invalid = 1
		manifest = $2
		next
	}
	NR == 7 {
		if (NF != 2 || $1 != "guest_disk" ||
		    $2 != "byte-identical") invalid = 1
		next
	}
	NR == 8 {
		if (NF != 2 || $1 != "qemu_format" || $2 != "qcow2")
			invalid = 1
		next
	}
	NR == 9 {
		if (NF != 2 || $1 != "qemu_virtual_size_bytes" ||
		    $2 != "2147483648") invalid = 1
		next
	}
	NR == 10 {
		if (NF != 2 || $1 != "qemu_cluster_size_bytes" ||
		    $2 != "65536") invalid = 1
		next
	}
	NR >= 11 && NR <= 13 {
		expected[11] = "artifact_size_bytes"
		expected[12] = "artifact_sha256"
		expected[13] = "artifact_sha512"
		if (NF != 2 || $1 != "allowed_difference" ||
		    $2 != expected[NR]) invalid = 1
		next
	}
	NR == 14 {
		if (NF != 2 || $1 != "result" || $2 != "pass")
			invalid = 1
		next
	}
	{ invalid = 1 }
	END {
		if ((artifact == "byte-identical" &&
		    manifest != "byte-identical") ||
		    (artifact == "not-byte-identical" &&
		    manifest != "declared-differences-only"))
			invalid = 1
		exit invalid || NR != 14
	}
' "$artifact_dir/equivalence.tsv" || reject

manifest_a=$artifact_dir/manifest-a.tsv
manifest_b=$artifact_dir/manifest-b.tsv
locked_package_inventory=$work_dir/locked-packages.tsv
manifest_a_package_inventory=$work_dir/manifest-a-packages.tsv
manifest_b_package_inventory=$work_dir/manifest-b-packages.tsv
write_locked_package_inventory \
	"$artifact_dir/inputs.lock" "$locked_package_inventory" || reject
validate_image_manifest \
	"$manifest_a" "$manifest_a_package_inventory" || reject
validate_image_manifest \
	"$manifest_b" "$manifest_b_package_inventory" || reject
cmp -s "$manifest_a_package_inventory" "$locked_package_inventory" || reject
cmp -s "$manifest_b_package_inventory" "$locked_package_inventory" || reject
normalize_manifest "$manifest_a" \
	"$work_dir/manifest-a.normalized" || reject
normalize_manifest "$manifest_b" \
	"$work_dir/manifest-b.normalized" || reject
cmp -s "$work_dir/manifest-a.normalized" \
	"$work_dir/manifest-b.normalized" || reject

main_manifest=$artifact_dir/manifest.tsv
equivalence=$artifact_dir/equivalence.tsv
equivalence_result=$(tsv_value "$main_manifest" equivalence_status) || reject
artifact_comparison=$(tsv_value "$equivalence" artifact) || reject
manifest_comparison=$(tsv_value "$equivalence" manifest) || reject
guest_disk_status=$(tsv_value "$equivalence" guest_disk) || reject
[ "$guest_disk_status" = byte-identical ] || reject
[ "$(tsv_value "$main_manifest" guest_disk_status)" = \
	byte-identical ] || reject
if [ "$artifact_comparison" = byte-identical ]; then
	[ "$equivalence_result" = byte-identical ] || reject
	[ "$manifest_comparison" = byte-identical ] || reject
	cmp -s "$manifest_a" "$manifest_b" || reject
else
	[ "$equivalence_result" = structural-equivalent ] || reject
	[ "$manifest_comparison" = declared-differences-only ] || reject
fi

source_commit=$(tsv_value "$main_manifest" source_commit) || reject
source_tree=$(tsv_value "$main_manifest" source_tree) || reject
artifact_a_sha256=$(tsv_value "$main_manifest" artifact_a_sha256) || reject
artifact_b_sha256=$(tsv_value "$main_manifest" artifact_b_sha256) || reject
inputs_bundle_sha256=$(tsv_value \
	"$main_manifest" inputs_bundle_sha256) || reject
inputs_lock_sha256=$(tsv_value "$main_manifest" inputs_lock_sha256) || reject
rootfs_tree_sha256=$(tsv_value \
	"$main_manifest" rootfs_tree_sha256) || reject
builder_toolchain_sha256=$(tsv_value \
	"$main_manifest" builder_toolchain_sha256) || reject
rootfs_tree_scope=$(tsv_value \
	"$main_manifest" rootfs_tree_scope) || reject
actual_inputs_lock_sha256=$(sha256_file "$artifact_dir/inputs.lock") || reject
[ "$inputs_lock_sha256" = "$actual_inputs_lock_sha256" ] || reject
trust_sha256=$(sha256_file "$artifact_dir/release-trust") || reject
awk -F '=' -v expected="$trust_sha256" '
	NR == 1 {
		if (NF != 2 || $1 != "schema" ||
		    $2 != "HostImageReleaseTrustHighWater/v1") invalid = 1
		next
	}
	NR == 2 {
		if (NF != 2 || $1 != "sequence" || $2 != "1") invalid = 1
		next
	}
	NR == 3 {
		if (NF != 2 || $1 != "trust_sha256" || $2 != expected)
			invalid = 1
		next
	}
	NR == 4 {
		if (NF != 2 || $1 != "state_sha256" ||
		    length($2) != 64 || $2 !~ /^[0-9a-f]+$/)
			invalid = 1
		next
	}
	{ invalid = 1 }
	END { exit invalid || NR != 4 }
' "$artifact_dir/release-high-water" || reject

for image_manifest in "$manifest_a" "$manifest_b"; do
	[ "$(tsv_value "$image_manifest" source_commit)" = "$source_commit" ] &&
		[ "$(tsv_value "$image_manifest" source_tree)" = "$source_tree" ] &&
		[ "$(tsv_value "$image_manifest" inputs_lock_sha256)" = \
		"$inputs_lock_sha256" ] &&
		[ "$(tsv_value "$image_manifest" inputs_bundle_sha256)" = \
		"$inputs_bundle_sha256" ] &&
		[ "$(tsv_value "$image_manifest" rootfs_tree_sha256)" = \
		"$rootfs_tree_sha256" ] &&
		[ "$(tsv_value "$image_manifest" builder_toolchain_sha256)" = \
		"$builder_toolchain_sha256" ] &&
		[ "$(tsv_value "$image_manifest" rootfs_tree_scope)" = \
		"$rootfs_tree_scope" ] || reject
done
[ "$(tsv_value "$manifest_a" artifact_sha256)" = \
	"$artifact_a_sha256" ] &&
	[ "$(tsv_value "$manifest_b" artifact_sha256)" = \
	"$artifact_b_sha256" ] || reject
if [ "$artifact_comparison" = byte-identical ]; then
	[ "$artifact_a_sha256" = "$artifact_b_sha256" ] || reject
else
	[ "$artifact_a_sha256" != "$artifact_b_sha256" ] || reject
fi

artifact_source_bytes=$(metric_value \
	"$artifact_dir/metrics.tsv" artifact_source_bytes) || reject
artifact_b_source_bytes=$(metric_value \
	"$artifact_dir/metrics.tsv" artifact_b_source_bytes) || reject
filesystem_used_kib=$(metric_value \
	"$artifact_dir/metrics.tsv" filesystem_used_kib) || reject
package_count=$(metric_value \
	"$artifact_dir/metrics.tsv" package_count) || reject
[ "$(tsv_value "$manifest_a" artifact_size_bytes)" = \
	"$artifact_source_bytes" ] &&
	[ "$(tsv_value "$manifest_b" artifact_size_bytes)" = \
	"$artifact_b_source_bytes" ] &&
	[ "$(tsv_value "$manifest_a" rootfs_used_kib)" = \
	"$filesystem_used_kib" ] &&
	[ "$(tsv_value "$manifest_a" package_count)" = "$package_count" ] ||
	reject

validate_release_descriptor "$artifact_dir/release-a" || reject
validate_release_descriptor "$artifact_dir/release-b" || reject
for release_label in a b; do
	release_file=$artifact_dir/release-$release_label
	release_hash_file=$artifact_dir/release-$release_label.sha256
	release_hash=$(sha256_file "$release_file") || reject
	awk -F '=' -v expected="$release_hash" '
		NR == 1 {
			if (NF != 2 || $1 != "schema" ||
			    $2 != "HostImageReleaseHash/v1") invalid = 1
			next
		}
		NR == 2 {
			if (NF != 2 || $1 != "sha256" || $2 != expected)
				invalid = 1
			next
		}
		{ invalid = 1 }
		END { exit invalid || NR != 2 }
	' "$release_hash_file" || reject
	[ "$(release_value "$release_file" inputs_lock_sha256)" = \
		"$inputs_lock_sha256" ] &&
		[ "$(release_value "$release_file" inputs_bundle_sha256)" = \
		"$inputs_bundle_sha256" ] || reject
done
[ "$(release_value "$artifact_dir/release-a" manifest_sha256)" = \
	"$(sha256_file "$manifest_a")" ] &&
	[ "$(release_value "$artifact_dir/release-b" manifest_sha256)" = \
	"$(sha256_file "$manifest_b")" ] &&
	[ "$(release_value "$artifact_dir/release-a" image_sha256)" = \
	"$artifact_a_sha256" ] &&
	[ "$(release_value "$artifact_dir/release-b" image_sha256)" = \
	"$artifact_b_sha256" ] || reject

awk -F '[=|]' '
	NR == 1 && $0 == "schema=HostImageReleaseTrust/v1" { next }
	NR == 2 && $0 == "sequence=1" { next }
	NR == 3 && $0 == "previous_hash=none" { next }
	NR == 4 && $0 == "root=primary" { next }
	NR == 5 && $0 == "root=spare" { next }
	NR == 6 {
		if ($1 != "release_key" || $2 != "baseline" ||
		    $3 !~ /^(ssh-|ecdsa-|sk-)/ || $4 == "" ||
		    $5 != "ajo-hostimage" || $6 != "1" ||
		    $7 != "0" || $8 != "active")
			invalid = 1
		else
			print "baseline namespaces=\"ajo-hostimage\" " $3 " " $4
		next
	}
	{ invalid = 1 }
	END { exit invalid || NR != 6 }
' "$artifact_dir/release-trust" > "$work_dir/release-allowed" || reject
[ -s "$work_dir/release-allowed" ] || reject

ssh-keygen -Y verify \
	-f "$artifact_dir/release-roots" \
	-I primary \
	-n ajo-hostimage-trust \
	-s "$artifact_dir/release-trust.sig" \
	< "$artifact_dir/release-trust" >/dev/null 2>&1 || reject
for release_label in a b; do
	ssh-keygen -Y verify \
		-f "$work_dir/release-allowed" \
		-I baseline \
		-n ajo-hostimage \
		-s "$artifact_dir/release-$release_label.sig" \
		< "$artifact_dir/release-$release_label" >/dev/null 2>&1 ||
		reject
done

printf '[ajo] baseline artifact verified: %s\n' "$artifact_dir"
