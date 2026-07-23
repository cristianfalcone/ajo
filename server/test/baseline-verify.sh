#!/bin/sh
set -eu

export LC_ALL=C

carriage_return=$(printf '\r')

error() {
	printf '[ajo] [error] %s\n' "$*" >&2
}

reject() {
	error 'baseline artifact verification failed'
	exit 1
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
script_dir=$(CDPATH='' cd -- "$script_dir" 2>/dev/null &&
	pwd -P 2>/dev/null) || reject
contract=$script_dir/baseline-contract.tsv
[ -f "$contract" ] && [ ! -L "$contract" ] || reject

for required_command in awk sha256sum; do
	command -v "$required_command" >/dev/null 2>&1 || {
		error "required command not found: $required_command"
		exit 1
	}
done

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
' "$contract" 2>/dev/null) || reject

expected_count=0
while IFS= read -r required_file; do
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

contract_hash_output=$(sha256sum "$contract" 2>/dev/null) || reject
contract_sha256=${contract_hash_output%% *}
checksums_hash_output=$(
	sha256sum "$artifact_dir/checksums.sha256" 2>/dev/null
) || reject
checksums_sha256=${checksums_hash_output%% *}

if ! awk -F '\t' \
	-v artifact_dir="$artifact_dir" \
	-v contract_sha256="$contract_sha256" \
	-v checksums_sha256="$checksums_sha256" '
	function is_hex(value, size) {
		return length(value) == size && value ~ /^[0-9a-f]+$/
	}

	function read_tsv(path, expected,    item) {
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

	function validate_evidence(    row, file, path, count, part) {
		for (row = 1; row <= evidence_count; row++) {
			file = evidence_order[row]
			path = artifact_dir "/" file
			status = getline record < path
			close(path)
			if (status != 1) {
				invalid = 1
				continue
			}
			if (evidence_type[file] == "text") {
				if (record != "schema=" evidence_schema[file])
					invalid = 1
			} else {
				count = split(record, part, "\t")
				if (count != 2 || part[1] != "schema" ||
				    part[2] != evidence_schema[file])
					invalid = 1
			}
		}
	}

	function validate_guest_metrics(    path, row, count, part, filesystem_accounted) {
		path = artifact_dir "/guest-metrics.tsv"
		status = getline record < path
		if (status != 1) {
			invalid = 1
			close(path)
			return
		}
		for (row = 1; row <= guest_field_count; row++) {
			status = getline record < path
			if (status != 1) {
				invalid = 1
				close(path)
				return
			}
			count = split(record, part, "\t")
			if (count != 2 ||
			    part[1] != guest_field_order[row] ||
			    (guest_field_type[part[1]] == "uint" &&
			    part[2] !~ /^[0-9]+$/) ||
			    ((part[1] in metric_actual) &&
			    part[2] != metric_actual[part[1]]))
				invalid = 1
			guest_value[guest_field_order[row]] = part[2]
		}
		status = getline record < path
		if (status != 0) invalid = 1
		close(path)
		filesystem_accounted = guest_value["filesystem_used_kib"] + \
			guest_value["filesystem_available_kib"] + \
			guest_value["filesystem_reserved_kib"]
		if (guest_value["memory_total_kib"] < 458752 ||
		    guest_value["memory_total_kib"] > 524288 ||
		    guest_value["process_skipped_count"] != 0 ||
		    guest_value["filesystem_total_kib"] != filesystem_accounted)
			invalid = 1
	}

	function validate_workload(    path, row, count, part, key) {
		path = artifact_dir "/workload.tsv"
		status = getline record < path
		count = split(record, part, "\t")
		if (status != 1 || count != 2 || part[1] != "schema" ||
		    part[2] != evidence_schema["workload.tsv"]) {
			invalid = 1
			close(path)
			return
		}
		for (row = 1; row <= workload_field_count; row++) {
			status = getline record < path
			if (status != 1) {
				invalid = 1
				close(path)
				return
			}
			count = split(record, part, "\t")
			key = workload_field_order[row]
			if (count != 2 || part[1] != key)
				invalid = 1
			if (workload_field_type[key] == "literal" &&
			    part[2] != workload_field_constraint[key])
				invalid = 1
			if (workload_field_type[key] == "metric_uint" &&
			    (part[2] !~ /^[0-9]+$/ ||
			    part[2] != \
			    metric_actual[workload_field_constraint[key]]))
				invalid = 1
		}
		status = getline record < path
		if (status != 0) invalid = 1
		close(path)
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
			    name == "checksums.sha256" || checksum_seen[name]++)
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
		meta_allowed["commit_schema"] = 1
	}

	NR == 1 {
		if (NF != 2 || $1 != "contract" ||
		    $2 != "ajo.baseline.contract.v1")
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

	$1 == "evidence" {
		if (NF != 4 || $2 !~ /^[a-z0-9][a-z0-9.-]*$/ ||
		    evidence_seen[$2]++ ||
		    ($3 != "text" && $3 != "tsv") ||
		    $4 !~ /^[a-z][a-z0-9.-]*$/)
			invalid = 1
		else {
			evidence_order[++evidence_count] = $2
			evidence_type[$2] = $3
			evidence_schema[$2] = $4
		}
		next
	}

	$1 == "guest_field" {
		if (NF != 3 || $2 !~ /^[a-z][a-z0-9_]*$/ ||
		    guest_field_seen[$2]++ || $3 != "uint")
			invalid = 1
		else {
			guest_field_order[++guest_field_count] = $2
			guest_field_type[$2] = $3
		}
		next
	}

	$1 == "workload_field" {
		if (NF != 4 || $2 !~ /^[a-z][a-z0-9_]*$/ ||
		    workload_field_seen[$2]++ ||
		    ($3 != "literal" && $3 != "metric_uint") ||
		    $4 == "" ||
		    ($3 == "metric_uint" &&
		    $4 !~ /^[a-z][a-z0-9_]*$/))
			invalid = 1
		else {
			workload_field_order[++workload_field_count] = $2
			workload_field_type[$2] = $3
			workload_field_constraint[$2] = $4
		}
		next
	}

	$1 == "field" {
		if (NF != 4 || $2 !~ /^[a-z][a-z0-9_]*$/ ||
		    field_seen[$2]++ ||
		    ($3 != "literal" && $3 != "sha256" &&
		    $3 != "git_oid") ||
		    (($3 == "sha256" || $3 == "git_oid") && $4 != "-"))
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
		    file_mode["checksums.sha256"] != "required" ||
		    file_mode["commit.tsv"] != "control" ||
		    field_count == 0 || metric_count == 0 ||
		    guest_field_count == 0 ||
		    workload_field_count == 0 ||
		    evidence_count == 0 || !is_hex(contract_sha256, 64) ||
		    !is_hex(checksums_sha256, 64))
			invalid = 1
		for (key in evidence_seen)
			if (file_mode[key] != "required") invalid = 1
		for (key in workload_field_seen)
			if (workload_field_type[key] == "metric_uint" &&
			    !(workload_field_constraint[key] in metric_seen))
				invalid = 1
		if (field_constraint["schema"] != meta["manifest_schema"])
			invalid = 1

		validate_manifest()
		validate_metrics()
		validate_budgets()
		validate_evidence()
		validate_guest_metrics()
		validate_workload()
		validate_checksums()
		validate_commit()
		exit invalid
	}
' "$contract" 2>/dev/null; then
	reject
fi

if ! (CDPATH='' cd -- "$artifact_dir" &&
	sha256sum -c checksums.sha256 >/dev/null 2>&1); then
	reject
fi

printf '[ajo] baseline artifact verified: %s\n' "$artifact_dir"
