#!/bin/sh
set -eu
export LC_ALL=C

error() {
	printf '[ajo] [error] %s\n' "$*" >&2
}

usage() {
	usage_status=$1
	usage_line='usage: guest-baseline.sh filesystem|package-closures|packages|processes|services|world'
	if [ "$usage_status" -eq 0 ]; then
		printf '[ajo] %s\n' "$usage_line"
	else
		printf '[ajo] [error] %s\n' "$usage_line" >&2
	fi
	exit "$usage_status"
}

validate_root() {
	case $1 in
		/*) ;;
		*) return 1 ;;
	esac
	case $1 in
		*'	'*|*'
'*) return 1 ;;
	esac
}

guest_capture_dir=
guest_capture_dir_identity=
guest_capture_file=
guest_capture_file_identity=
guest_capture_descriptor=
guest_capture_io=
guest_scratch_file=
guest_scratch_file_identity=
guest_scratch_descriptor=
guest_scratch_io=
guest_capture_owner_uid=
capture_pending_signal_status=
capture_cleanup_active=false
capture_final_status=0
capture_creation_active=false

capture_directory_identity() {
	if [ "$capture_creation_active" = true ]; then
		trap '' HUP INT TERM
	fi
	capture_identity_path=$1
	[ -d "$capture_identity_path" ] && [ ! -L "$capture_identity_path" ] || return 1
	capture_identity_value=$(stat -c '%d:%i:%u:%a' "$capture_identity_path" 2>/dev/null) || return 1
	capture_saved_ifs=$IFS
	IFS=:
	# shellcheck disable=SC2086 # Split the validated stat tuple on colons.
	set -- $capture_identity_value
	IFS=$capture_saved_ifs
	[ "$#" -eq 4 ] || return 1
	[ -n "$1" ] && [ -n "$2" ] && [ -n "$3" ] && [ -n "$4" ] || return 1
	case $1:$2:$3:$4 in
		*[!0-9:]*) return 1 ;;
	esac
	[ "$3" = "$guest_capture_owner_uid" ] && [ "$4" = 700 ] || return 1
	printf '%s:%s\n' "$1" "$2"
}

capture_file_identity() {
	if [ "$capture_creation_active" = true ]; then
		trap '' HUP INT TERM
	fi
	capture_identity_path=$1
	[ -f "$capture_identity_path" ] && [ ! -L "$capture_identity_path" ] || return 1
	capture_identity_value=$(stat -c '%d:%i:%u:%a' "$capture_identity_path" 2>/dev/null) || return 1
	capture_saved_ifs=$IFS
	IFS=:
	# shellcheck disable=SC2086 # Split the validated stat tuple on colons.
	set -- $capture_identity_value
	IFS=$capture_saved_ifs
	[ "$#" -eq 4 ] || return 1
	[ -n "$1" ] && [ -n "$2" ] && [ -n "$3" ] && [ -n "$4" ] || return 1
	case $1:$2:$3:$4 in
		*[!0-9:]*) return 1 ;;
	esac
	[ "$3" = "$guest_capture_owner_uid" ] && [ "$4" = 600 ] || return 1
	printf '%s:%s\n' "$1" "$2"
}

capture_descriptor_identity() {
	if [ "$capture_creation_active" = true ]; then
		trap '' HUP INT TERM
	fi
	capture_descriptor=$1
	case $capture_descriptor in
		3|4) ;;
		*) return 1 ;;
	esac
	capture_descriptor_path=/proc/self/fd/$capture_descriptor
	[ -f "$capture_descriptor_path" ] || return 1
	capture_identity_value=$(stat -Lc '%d:%i:%u:%a' \
		"$capture_descriptor_path" 2>/dev/null) || return 1
	capture_saved_ifs=$IFS
	IFS=:
	# shellcheck disable=SC2086 # Split the validated stat tuple on colons.
	set -- $capture_identity_value
	IFS=$capture_saved_ifs
	[ "$#" -eq 4 ] || return 1
	[ -n "$1" ] && [ -n "$2" ] && [ -n "$3" ] && [ -n "$4" ] || return 1
	case $1:$2:$3:$4 in
		*[!0-9:]*) return 1 ;;
	esac
	[ "$3" = "$guest_capture_owner_uid" ] && [ "$4" = 600 ] || return 1
	printf '%s:%s\n' "$1" "$2"
}

capture_directory_is_owned() {
	[ -n "$guest_capture_dir" ] && [ -n "$guest_capture_dir_identity" ] || return 1
	capture_current_identity=$(capture_directory_identity "$guest_capture_dir") || return 1
	[ "$capture_current_identity" = "$guest_capture_dir_identity" ]
}

capture_file_is_owned() {
	capture_owned_path=$1
	capture_owned_identity=$2
	capture_owned_descriptor=$3
	[ -n "$capture_owned_path" ] && [ -n "$capture_owned_identity" ] || return 1
	capture_current_identity=$(capture_file_identity "$capture_owned_path") || return 1
	[ "$capture_current_identity" = "$capture_owned_identity" ] || return 1
	if [ -n "$capture_owned_descriptor" ]; then
		capture_current_identity=$(capture_descriptor_identity \
			"$capture_owned_descriptor") || return 1
		[ "$capture_current_identity" = "$capture_owned_identity" ] || return 1
	fi
}

capture_state_is_owned() {
	capture_directory_is_owned || return 1
	for capture_entry in \
		"$guest_capture_dir"/* \
		"$guest_capture_dir"/.[!.]* \
		"$guest_capture_dir"/..?*; do
		if [ ! -e "$capture_entry" ] && [ ! -L "$capture_entry" ]; then
			continue
		fi
		case $capture_entry in
			"$guest_capture_file")
				capture_file_is_owned "$capture_entry" \
					"$guest_capture_file_identity" \
					"$guest_capture_descriptor" || return 1
				;;
			"$guest_scratch_file")
				capture_file_is_owned "$capture_entry" \
					"$guest_scratch_file_identity" \
					"$guest_scratch_descriptor" || return 1
				;;
			*) return 1 ;;
		esac
	done
	if [ -n "$guest_capture_file_identity" ]; then
		capture_file_is_owned "$guest_capture_file" \
			"$guest_capture_file_identity" \
			"$guest_capture_descriptor" || return 1
	elif [ -n "$guest_capture_file" ] && \
		{ [ -e "$guest_capture_file" ] || [ -L "$guest_capture_file" ]; }; then
		return 1
	fi
	if [ -n "$guest_scratch_file_identity" ]; then
		capture_file_is_owned "$guest_scratch_file" \
			"$guest_scratch_file_identity" \
			"$guest_scratch_descriptor" || return 1
	elif [ -n "$guest_scratch_file" ] && \
		{ [ -e "$guest_scratch_file" ] || [ -L "$guest_scratch_file" ]; }; then
		return 1
	fi
}

open_capture_descriptor() {
	capture_open_descriptor=$1
	capture_open_path=$2
	capture_open_status=0
	case $capture_open_descriptor in
		3)
			if { command exec 3<> "$capture_open_path"; } 2>/dev/null; then
				capture_open_status=0
			else
				capture_open_status=$?
			fi
			;;
		4)
			if { command exec 4<> "$capture_open_path"; } 2>/dev/null; then
				capture_open_status=0
			else
				capture_open_status=$?
			fi
			;;
		*) capture_open_status=1 ;;
	esac
	return "$capture_open_status"
}

close_capture_descriptors() {
	if [ -n "$guest_capture_descriptor" ]; then
		case $guest_capture_descriptor in
			3) command exec 3>&- ;;
			*) return 1 ;;
		esac
		guest_capture_descriptor=
	fi
	if [ -n "$guest_scratch_descriptor" ]; then
		case $guest_scratch_descriptor in
			4) command exec 4>&- ;;
			*) return 1 ;;
		esac
		guest_scratch_descriptor=
	fi
	guest_capture_io=
	guest_scratch_io=
}

create_capture_internal_file() {
	capture_internal_name=$1
	capture_internal_path=$guest_capture_dir/$capture_internal_name
	capture_state_is_owned || return 1
	[ ! -e "$capture_internal_path" ] && [ ! -L "$capture_internal_path" ] || return 1
	if ! (trap '' HUP INT TERM; set -C; umask 077; \
		: > "$capture_internal_path") 2>/dev/null; then
		return 1
	fi
	capture_internal_identity=$(capture_file_identity "$capture_internal_path") || return 1
	case $capture_internal_name in
		output)
			guest_capture_file=$capture_internal_path
			guest_capture_file_identity=$capture_internal_identity
			guest_capture_descriptor=3
			guest_capture_io=/proc/self/fd/3
			open_capture_descriptor 3 "$guest_capture_file" || return 1
			capture_internal_descriptor_identity=$(capture_descriptor_identity 3) || return 1
			[ "$capture_internal_descriptor_identity" = \
				"$guest_capture_file_identity" ] || return 1
			;;
		scratch)
			guest_scratch_file=$capture_internal_path
			guest_scratch_file_identity=$capture_internal_identity
			guest_scratch_descriptor=4
			guest_scratch_io=/proc/self/fd/4
			open_capture_descriptor 4 "$guest_scratch_file" || return 1
			capture_internal_descriptor_identity=$(capture_descriptor_identity 4) || return 1
			[ "$capture_internal_descriptor_identity" = \
				"$guest_scratch_file_identity" ] || return 1
			;;
		*) return 1 ;;
	esac
	capture_state_is_owned
}

swap_capture_streams() {
	capture_state_is_owned || return 1
	capture_previous_io=$guest_capture_io
	guest_capture_io=$guest_scratch_io
	guest_scratch_io=$capture_previous_io
	capture_state_is_owned
}

defer_capture_signal() {
	[ -n "$capture_pending_signal_status" ] || capture_pending_signal_status=$1
}

install_deferred_capture_signal_traps() {
	trap 'defer_capture_signal 129' HUP
	trap 'defer_capture_signal 130' INT
	trap 'defer_capture_signal 143' TERM
}

install_running_capture_signal_traps() {
	trap 'exit_on_capture_signal 129' HUP
	trap 'exit_on_capture_signal 130' INT
	trap 'exit_on_capture_signal 143' TERM
}

exit_on_capture_signal() {
	defer_capture_signal "$1"
	if [ "$capture_cleanup_active" = true ]; then
		return 0
	fi
	capture_cleanup_active=true
	install_deferred_capture_signal_traps
	exit "$capture_pending_signal_status"
}

exit_on_final_capture_signal() {
	if [ "$capture_final_status" -ne 0 ]; then
		exit "$capture_final_status"
	fi
	if [ -n "$capture_pending_signal_status" ]; then
		exit "$capture_pending_signal_status"
	fi
	exit "$1"
}

install_final_capture_signal_traps() {
	trap 'exit_on_final_capture_signal 129' HUP
	trap 'exit_on_final_capture_signal 130' INT
	trap 'exit_on_final_capture_signal 143' TERM
}

remove_capture_resources() {
	[ -n "$guest_capture_dir" ] || return 0
	if ! capture_state_is_owned; then
		if ! close_capture_descriptors; then
			return 1
		fi
		return 1
	fi
	close_capture_descriptors || return 1
	capture_state_is_owned || return 1
	if [ -n "$guest_capture_file_identity" ]; then
		capture_file_is_owned "$guest_capture_file" \
			"$guest_capture_file_identity" '' || return 1
		rm -f -- "$guest_capture_file" 2>/dev/null || :
		[ ! -e "$guest_capture_file" ] && [ ! -L "$guest_capture_file" ] || return 1
		guest_capture_file_identity=
		capture_state_is_owned || return 1
	fi
	if [ -n "$guest_scratch_file_identity" ]; then
		capture_file_is_owned "$guest_scratch_file" \
			"$guest_scratch_file_identity" '' || return 1
		rm -f -- "$guest_scratch_file" 2>/dev/null || :
		[ ! -e "$guest_scratch_file" ] && [ ! -L "$guest_scratch_file" ] || return 1
		guest_scratch_file_identity=
		capture_state_is_owned || return 1
	fi
	capture_directory_is_owned || return 1
	rmdir -- "$guest_capture_dir" 2>/dev/null || :
	[ ! -e "$guest_capture_dir" ] && [ ! -L "$guest_capture_dir" ] || return 1
	guest_capture_dir=
	guest_capture_dir_identity=
}

cleanup_capture() {
	capture_status=$? capture_cleanup_active=true
	install_deferred_capture_signal_traps
	trap - EXIT
	set +e
	if ! remove_capture_resources; then
		error 'cannot safely remove guest baseline temporary directory'
		[ "$capture_status" -ne 0 ] || capture_status=1
	fi
	capture_final_status=$capture_status
	install_final_capture_signal_traps
	if [ "$capture_final_status" -eq 0 ] && \
		[ -n "$capture_pending_signal_status" ]; then
		capture_final_status=$capture_pending_signal_status
	fi
	exit "$capture_final_status"
}

# Data I/O stays bound to descriptors opened inside the unpredictable mode-0700
# directory. That excludes other UIDs and prevents a later path replacement
# from redirecting collection or emission. POSIX shell cannot unlink by file
# descriptor, so cleanup assumes commands running as this same UID are trusted;
# every observed replacement still fails closed without removing that path.
# SIGKILL cannot run traps and may leave this attributable private directory.
# Its outer ephemeral VM/session owner, not this process, must discard it.

create_capture_files() {
	guest_tmp_root=${AJO_BASELINE_TMP_ROOT:-/tmp}
	if ! validate_root "$guest_tmp_root" || [ ! -d "$guest_tmp_root" ] || \
		[ -L "$guest_tmp_root" ]; then
		error 'guest baseline temporary root is invalid'
		return 1
	fi
	guest_capture_owner_uid=$(id -u 2>/dev/null) || {
		error 'cannot identify guest baseline temporary owner'
		return 1
	}
	case $guest_capture_owner_uid in
		''|*[!0-9]*)
			error 'guest baseline temporary owner is invalid'
			return 1
			;;
	esac
	guest_capture_prefix=$guest_tmp_root/ajo-guest-baseline.
	capture_creation_active=true
	install_deferred_capture_signal_traps
	if ! guest_capture_dir=$(
		trap '' HUP INT TERM
		umask 077
		mktemp -d "$guest_capture_prefix"'XXXXXX' 2>/dev/null
	); then
		error 'cannot create guest baseline temporary directory'
		return 1
	fi
	case $guest_capture_dir in
		"$guest_capture_prefix"*) ;;
		*)
			error 'temporary command returned an unexpected guest baseline directory'
			return 1
			;;
	esac
	guest_capture_suffix=${guest_capture_dir#"$guest_capture_prefix"}
	case $guest_capture_suffix in
		''|*/*)
			error 'temporary command returned an unexpected guest baseline directory'
			return 1
			;;
	esac
	guest_capture_dir_identity=$(
		trap '' HUP INT TERM
		capture_directory_identity "$guest_capture_dir"
	) || {
		error 'cannot identify guest baseline temporary directory'
		return 1
	}
	create_capture_internal_file output || {
		error 'cannot create guest baseline output file'
		return 1
	}
	create_capture_internal_file scratch || {
		error 'cannot create guest baseline scratch file'
		return 1
	}
	capture_creation_active=false
	install_running_capture_signal_traps
	if [ -n "$capture_pending_signal_status" ]; then
		exit "$capture_pending_signal_status"
	fi
}

emit_capture() {
	capture_state_is_owned || {
		error 'guest baseline capture ownership changed before output'
		return 1
	}
	if ! cat -- "$guest_capture_io" 2>/dev/null; then
		error 'cannot emit guest baseline data'
		return 1
	fi
	capture_state_is_owned || {
		error 'guest baseline capture ownership changed during output'
		return 1
	}
}

collect_filesystem() {
	filesystem_root=${AJO_BASELINE_FILESYSTEM_ROOT:-/}
	validate_root "$filesystem_root" || {
		error 'guest baseline filesystem root is invalid'
		return 1
	}
	capture_state_is_owned || {
		error 'guest baseline capture ownership changed before filesystem collection'
		return 1
	}
	if ! df -Pk "$filesystem_root" > "$guest_scratch_io" 2>/dev/null; then
		error 'cannot read guest filesystem metrics'
		return 1
	fi
	capture_state_is_owned || {
		error 'guest baseline capture ownership changed during filesystem collection'
		return 1
	}
	if ! awk '
		NR == 1 { next }
		NR == 2 && NF >= 6 && $2 ~ /^[0-9]+$/ && $3 ~ /^[0-9]+$/ &&
			$4 ~ /^[0-9]+$/ && $2 >= $3 + $4 {
			print "schema\tajo.baseline.filesystem.v1"
			print "total_kib\t" $2
			print "used_kib\t" $3
			print "available_kib\t" $4
			print "reserved_kib\t" ($2 - $3 - $4)
			valid = 1
			next
		}
		{ invalid = 1 }
		END { if (!valid || invalid || NR != 2) exit 1 }
	' "$guest_scratch_io" > "$guest_capture_io" 2>/dev/null; then
		error 'cannot collect guest filesystem metrics'
		return 1
	fi
	capture_state_is_owned || {
		error 'guest baseline capture ownership changed while parsing filesystem metrics'
		return 1
	}
}

write_installed_package_records() {
	awk '
		function reset_record() {
			package = version = installed = dependencies = provides = ""
			package_seen = version_seen = installed_seen = dependencies_seen = 0
			provides_seen = 0
			record_seen = 0
		}
		function emit_record() {
			if (!record_seen) return
			if (!package_seen || !version_seen || !installed_seen ||
				package !~ /^[^[:space:]]+$/ || version !~ /^[^[:space:]]+$/ ||
				installed !~ /^[0-9]+$/ || index(dependencies, tab) ||
				index(dependencies, cr) || index(provides, tab) ||
				index(provides, cr)) exit 1
			print package "\t" version "\t" installed "\t" dependencies "\t" provides
			emitted++
			reset_record()
		}
		BEGIN { tab = sprintf("\t"); cr = sprintf("\r"); reset_record() }
		$0 == "" { emit_record(); next }
		{ record_seen = 1 }
		index($0, "P:") == 1 {
			if (package_seen++) exit 1
			package = substr($0, 3)
			next
		}
		index($0, "V:") == 1 {
			if (version_seen++) exit 1
			version = substr($0, 3)
			next
		}
		index($0, "I:") == 1 {
			if (installed_seen++) exit 1
			installed = substr($0, 3)
			next
		}
		index($0, "D:") == 1 {
			if (dependencies_seen++) exit 1
			dependencies = substr($0, 3)
			next
		}
		index($0, "p:") == 1 {
			if (provides_seen++) exit 1
			provides = substr($0, 3)
			next
		}
		END { emit_record(); if (emitted == 0) exit 1 }
	' "$1"
}

prepare_installed_package_records() {
	installed_db=${AJO_BASELINE_APK_DB:-/lib/apk/db/installed}
	if ! validate_root "$installed_db" || [ ! -f "$installed_db" ]; then
		error 'guest APK installed database is invalid'
		return 1
	fi
	capture_state_is_owned || {
		error 'guest baseline capture ownership changed before package collection'
		return 1
	}
	if ! write_installed_package_records "$installed_db" > \
		"$guest_scratch_io" 2>/dev/null; then
		error 'cannot parse guest APK installed database'
		return 1
	fi
	capture_state_is_owned || {
		error 'guest baseline capture ownership changed while parsing packages'
		return 1
	}
	if ! LC_ALL=C sort "$guest_scratch_io" > "$guest_capture_io" 2>/dev/null; then
		error 'cannot sort guest package inventory'
		return 1
	fi
	capture_state_is_owned || {
		error 'guest baseline capture ownership changed while sorting packages'
		return 1
	}
	if ! awk -F '\t' '
		NF != 5 || $1 !~ /^[^[:space:]]+$/ || $2 !~ /^[^[:space:]]+$/ ||
			$3 !~ /^[0-9]+$/ || seen[$1]++ { exit 1 }
	' "$guest_capture_io" >/dev/null 2>&1; then
		error 'guest package inventory contains invalid or duplicate names'
		return 1
	fi
}

collect_packages() {
	prepare_installed_package_records || return 1
	if ! awk -F '\t' '
		$1 == previous { exit 1 }
		{ previous = $1 }
	' "$guest_capture_io" >/dev/null 2>&1; then
		error 'guest package inventory contains duplicate names'
		return 1
	fi
	capture_state_is_owned || {
		error 'guest baseline capture ownership changed while validating packages'
		return 1
	}
	if ! {
		printf 'schema\tajo.baseline.packages.v1\n'
		printf 'name\tversion\tinstalled_bytes\tdirect_dependencies\tprovided_capabilities\n'
		cat -- "$guest_capture_io"
	} > "$guest_scratch_io" 2>/dev/null; then
		error 'cannot finalize guest package inventory'
		return 1
	fi
	capture_state_is_owned || {
		error 'guest baseline capture ownership changed while finalizing packages'
		return 1
	}
	if ! swap_capture_streams; then
		error 'cannot publish guest package inventory'
		return 1
	fi
}

collect_package_closures() {
	prepare_installed_package_records || return 1
	if ! {
		if apk dot --installed 2>/dev/null; then
			printf '__AJO_APK_DOT_COMPLETE__\n'
		fi
	} | awk -F '\t' '
		FILENAME == ARGV[1] {
			if (NF != 5 || $1 !~ /^[^[:space:]]+$/ ||
				$2 !~ /^[^[:space:]]+$/ || $3 !~ /^[0-9]+$/) {
				bad = 1
				next
			}
			package_id = $1 "-" $2
			if (package_id !~ /^[^"\\[:space:]]+$/ ||
				(package_id in id_name) || ($1 in package_version)) {
				bad = 1
				next
			}
			id_name[package_id] = $1
			package_version[$1] = $2
			package_bytes[$1] = $3
			package_order[++package_count] = $1
			installed_provider[$1] = 1
			provided_count = $5 == "" ? 0 : split($5, provided, " ")
			for (provided_index = 1; provided_index <= provided_count;
				provided_index++) {
				provided_name = provided[provided_index]
				constraint = match(provided_name, /[<>=~@]/)
				if (constraint) provided_name = substr(provided_name, 1, constraint - 1)
				if (provided_name !~ /^[^"\\[:space:]]+$/) bad = 1
				else installed_provider[provided_name] = 1
			}
			dependency_count = $4 == "" ? 0 : split($4, dependencies, " ")
			for (dependency_index = 1; dependency_index <= dependency_count;
				dependency_index++) {
				dependency = dependencies[dependency_index]
				if (substr(dependency, 1, 1) != "!") continue
				conflict_name = substr(dependency, 2)
				constraint = match(conflict_name, /[<>=~@]/)
				if (constraint) conflict_name = substr(conflict_name, 1, constraint - 1)
				if (conflict_name !~ /^[^"\\[:space:]]+$/) bad = 1
				else package_conflict[conflict_name] = 1
			}
			next
		}
		$0 == "__AJO_APK_DOT_COMPLETE__" {
			if (graph_state != 2 || marker_seen++) bad = 1
			next
		}
		graph_state == 0 {
			if ($0 == "digraph \"apkindex\" {") graph_state = 1
			else bad = 1
			next
		}
		graph_state == 2 {
			bad = 1
			next
		}
		$0 == "}" {
			graph_state = 2
			next
		}
		$0 == " rankdir=LR;" || $0 == "  rankdir=LR;" ||
			$0 == " node [shape=box];" || $0 == "  node [shape=box];" { next }
		index($0, " -> ") {
			edge = $0
			if (sub(/^  ?"/, "", edge) != 1) {
				bad = 1
				next
			}
			separator = index(edge, "\" -> \"")
			if (!separator) {
				bad = 1
				next
			}
			source_id = substr(edge, 1, separator - 1)
			remainder = substr(edge, separator + 6)
			closing_quote = index(remainder, "\"")
			if (!closing_quote) {
				bad = 1
				next
			}
			target_id = substr(remainder, 1, closing_quote - 1)
			suffix = substr(remainder, closing_quote + 1)
			if (suffix !~ /^\[[[:print:]]*\];$/ ||
				!(source_id in id_name) || !(target_id in id_name)) {
				bad = 1
				next
			}
			source_name = id_name[source_id]
			target_name = id_name[target_id]
			edge_key = source_name SUBSEP target_name
			if (!(edge_key in edge_seen)) {
				edge_seen[edge_key] = 1
				adjacency_count[source_name]++
				adjacency[source_name SUBSEP adjacency_count[source_name]] = \
					target_name
			}
			next
		}
		{
			standalone = $0
			if (sub(/^  "/, "", standalone) == 1) {
				closing_quote = index(standalone, "\"")
				if (!closing_quote) {
					bad = 1
					next
				}
				standalone_name = substr(standalone, 1, closing_quote - 1)
				standalone_suffix = substr(standalone, closing_quote + 1)
				if (standalone_suffix != " [style=dashed, color=red, fontcolor=red, shape=octagon];" ||
					standalone_name !~ /^[^"\\[:space:]]+$/ ||
					!(standalone_name in package_conflict) ||
					(standalone_name in installed_provider) ||
					standalone_seen[standalone_name]++) bad = 1
				next
			}
		}
		{ bad = 1 }
		END {
			if (bad || package_count == 0 || graph_state != 2 || marker_seen != 1)
				exit 1
			print "schema\tajo.baseline.package-closures.v1"
			print "name\tversion\tinstalled_bytes\tresolved_dependencies\tdependency_closure_count\tdependency_closure_installed_bytes"
			for (package_index = 1; package_index <= package_count; package_index++) {
				source_name = package_order[package_index]
				for (sort_index = 2; sort_index <= adjacency_count[source_name]; sort_index++) {
					sort_value = adjacency[source_name SUBSEP sort_index]
					sort_position = sort_index - 1
					while (sort_position >= 1 &&
						adjacency[source_name SUBSEP sort_position] > sort_value) {
						adjacency[source_name SUBSEP (sort_position + 1)] = \
							adjacency[source_name SUBSEP sort_position]
						sort_position--
					}
					adjacency[source_name SUBSEP (sort_position + 1)] = sort_value
				}
			}
			for (package_index = 1; package_index <= package_count; package_index++) {
				root = package_order[package_index]
				resolved_dependencies = ""
				for (direct_index = 1;
					direct_index <= adjacency_count[root]; direct_index++) {
					resolved_dependencies = resolved_dependencies \
						(resolved_dependencies == "" ? "" : " ") \
						adjacency[root SUBSEP direct_index]
				}
				seen[root SUBSEP root] = 1
				closure_count = closure_bytes = 0
				closure_changed = 1
				while (closure_changed) {
					closure_changed = 0
					for (closure_index = 1;
						closure_index <= package_count; closure_index++) {
						current = package_order[closure_index]
						if (!((root SUBSEP current) in seen)) continue
						direct_count = adjacency_count[current]
						for (direct_index = 1;
							direct_index <= direct_count; direct_index++) {
							dependency = adjacency[current SUBSEP direct_index]
							if (dependency == "" ||
								((root SUBSEP dependency) in seen)) continue
							seen[root SUBSEP dependency] = 1
							closure_count++
							closure_bytes += package_bytes[dependency]
							closure_changed = 1
						}
					}
				}
				printf "%s\t%s\t%s\t%s\t%d\t%.0f\n", root,
					package_version[root], package_bytes[root],
					resolved_dependencies, closure_count, closure_bytes
			}
		}
	' "$guest_capture_io" - > "$guest_scratch_io" 2>/dev/null; then
		error 'cannot resolve guest package dependency closures'
		return 1
	fi
	capture_state_is_owned || {
		error 'guest baseline capture ownership changed while resolving package closures'
		return 1
	}
	if ! swap_capture_streams; then
		error 'cannot publish guest package dependency closures'
		return 1
	fi
}

collect_world() {
	world_file=${AJO_BASELINE_WORLD_FILE:-/etc/apk/world}
	if ! validate_root "$world_file" || [ ! -f "$world_file" ]; then
		error 'guest APK world file is invalid'
		return 1
	fi
	capture_state_is_owned || {
		error 'guest baseline capture ownership changed before world collection'
		return 1
	}
	if ! awk '
		$0 == "" { next }
		$0 !~ /^[^[:space:]]+$/ { exit 1 }
		{ print; count++ }
		END { if (count == 0) exit 1 }
	' "$world_file" > "$guest_scratch_io" 2>/dev/null; then
		error 'cannot parse guest APK world file'
		return 1
	fi
	capture_state_is_owned || {
		error 'guest baseline capture ownership changed while parsing world entries'
		return 1
	}
	if ! LC_ALL=C sort "$guest_scratch_io" > "$guest_capture_io" 2>/dev/null; then
		error 'cannot sort guest APK world file'
		return 1
	fi
	capture_state_is_owned || {
		error 'guest baseline capture ownership changed while sorting world entries'
		return 1
	}
	if ! awk 'previous == $0 && NR > 1 { exit 1 } { previous = $0 }' \
		"$guest_capture_io" >/dev/null 2>&1; then
		error 'guest APK world file contains duplicate entries'
		return 1
	fi
	capture_state_is_owned || {
		error 'guest baseline capture ownership changed while validating world entries'
		return 1
	}
}

read_process_parent() {
	awk '
		$1 == "PPid:" {
			count++
			if (NF == 2 && $2 ~ /^[0-9]+$/) value = $2
			else invalid = 1
		}
		END {
			if (count == 1 && !invalid) print value
			else exit 1
		}
	' "$1/status" 2>/dev/null
}

read_process_sample() {
	awk '
		BEGIN {
			parent = rss = "unavailable"
			kernel_thread = 0
			rss_missing = "true"
		}
		$1 == "PPid:" {
			parent_count++
			if (NF == 2 && $2 ~ /^[0-9]+$/) parent_value = $2
			else parent_invalid = 1
		}
		$1 == "VmRSS:" {
			rss_count++
			if (NF == 3 && $2 ~ /^[0-9]+$/ && $3 == "kB") rss_value = $2
			else rss_invalid = 1
		}
		$1 == "Kthread:" {
			kernel_count++
			if (NF == 2 && $2 ~ /^1$/) kernel_value = 1
			else kernel_invalid = 1
		}
		END {
			if (parent_count == 1 && !parent_invalid) parent = parent_value
			if (rss_count == 1 && !rss_invalid) {
				rss = rss_value
				rss_missing = "false"
			} else if (rss_count != 0) rss_missing = "false"
			if (kernel_count == 1 && !kernel_invalid && kernel_value == 1)
				kernel_thread = 1
			print parent "\t" rss "\t" kernel_thread "\t" rss_missing
		}
	' "$1/status" 2>/dev/null
}

build_process_exclusions() {
	process_collector_pid=$$
	if [ "${AJO_BASELINE_PROC_SELF_PID+x}" = x ]; then
		[ "$proc_root" != /proc ] || return 1
		process_collector_pid=$AJO_BASELINE_PROC_SELF_PID
	fi
	case $process_collector_pid in
		''|*[!0-9]*) return 1 ;;
	esac
	[ "$process_collector_pid" -gt 1 ] || return 1
	[ -d "$proc_root/$process_collector_pid" ] || return 1

	process_exclusions='|'
	process_expected_excluded=0
	process_ancestry_seen='|'
	process_ancestry_pid=$process_collector_pid
	process_ancestry_reason=collector
	while true; do
		case $process_ancestry_seen in
			*"|$process_ancestry_pid|"*) return 1 ;;
		esac
		process_ancestry_seen=$process_ancestry_seen$process_ancestry_pid'|'
		process_parent=$(read_process_parent \
			"$proc_root/$process_ancestry_pid") || return 1
		case $process_parent in
			''|*[!0-9]*) return 1 ;;
		esac
		process_exclusions=$process_exclusions$process_ancestry_pid:$process_ancestry_reason:$process_parent'|'
		process_expected_excluded=$((process_expected_excluded + 1))
		[ "$process_parent" -gt 1 ] || break
		[ -d "$proc_root/$process_parent" ] || return 1
		process_grandparent=$(read_process_parent \
			"$proc_root/$process_parent") || return 1
		case $process_grandparent in
			''|*[!0-9]*) return 1 ;;
		esac
		[ "$process_grandparent" -gt 1 ] || break
		process_ancestry_pid=$process_parent
		process_ancestry_reason=session_ancestor
	done
}

capture_process_snapshot() {
	process_sampled=0
	process_skipped=0
	process_rss_sum=0
	process_excluded=0
	process_excluded_rss_sum=0
	process_enumerated=0
	process_tab=$(printf '\tX')
	process_tab=${process_tab%X}
	capture_state_is_owned || {
		error 'guest baseline capture ownership changed before process collection'
		return 1
	}
	: > "$guest_scratch_io"
	for process_dir in "$proc_root"/[0-9]*; do
		process_pid=${process_dir##*/}
		case $process_pid in
			''|*[!0-9]*) continue ;;
		esac
		process_enumerated=$((process_enumerated + 1))
		process_is_excluded=false
		case $process_exclusions in
			*"|$process_pid:collector:"*|*"|$process_pid:session_ancestor:"*)
				process_is_excluded=true ;;
		esac
		process_name=unavailable
		process_name_available=false
		if [ -d "$process_dir" ] && process_name_value=$(awk '
			NR == 1 { value = $0 }
			END { if (NR == 1) print value; else exit 1 }
		' "$process_dir/comm" 2>/dev/null); then
			case $process_name_value in
			''|*'	'*|*'
'*) ;;
			*)
				if printf '%s\n' "$process_name_value" | \
					LC_ALL=C grep -Eq '^[ -~]+$'; then
					process_name=$process_name_value
					process_name_available=true
				fi
				;;
			esac
		fi
		process_parent=unavailable
		process_rss=unavailable
		process_kernel_thread=0
		process_rss_missing=false
		if [ -d "$process_dir" ] && \
			process_sample=$(read_process_sample "$process_dir"); then
			IFS=$process_tab read -r process_parent process_rss \
				process_kernel_thread process_rss_missing <<EOF
$process_sample
EOF
		fi

		if [ "$process_is_excluded" = true ]; then
			[ "$process_name_available" = true ] || {
				error 'cannot audit an excluded guest process name'
				return 1
			}
			case $process_parent:$process_rss in
				*[!0-9:]*|:*|*:)
					error 'cannot audit an excluded guest process RSS value'
					return 1
					;;
			esac
			case $process_exclusions in
				*"|$process_pid:collector:$process_parent|"*)
					process_disposition=excluded
					process_reason=collector
					;;
				*"|$process_pid:session_ancestor:$process_parent|"*)
					process_disposition=excluded
					process_reason=session_ancestor
					;;
				*)
					error 'guest process ancestry changed during the snapshot'
					return 1
					;;
			esac
			process_excluded=$((process_excluded + 1))
			process_excluded_rss_sum=$((process_excluded_rss_sum + process_rss))
		elif [ "$process_name_available" = true ] && \
			[ "$process_kernel_thread" -eq 1 ] && \
			[ "$process_rss_missing" = true ] && \
			printf '%s\n' "$process_parent" | \
			LC_ALL=C grep -Eq '^[0-9]+$'; then
			process_rss=0
			process_disposition=sampled
			process_reason=kernel_thread
			process_sampled=$((process_sampled + 1))
		elif [ "$process_name_available" = true ] && \
			printf '%s\n' "$process_parent:$process_rss" | \
			LC_ALL=C grep -Eq '^[0-9]+:[0-9]+$'; then
			process_disposition=sampled
			process_reason=idle
			process_sampled=$((process_sampled + 1))
			process_rss_sum=$((process_rss_sum + process_rss))
		else
			process_disposition=skipped
			process_reason=unavailable
			process_skipped=$((process_skipped + 1))
		fi
		if ! printf '%s\t%s\t%s\t%s\t%s\t%s\n' \
			"$process_pid" "$process_parent" "$process_name" "$process_rss" \
			"$process_disposition" "$process_reason" >> \
			"$guest_scratch_io" 2>/dev/null; then
			error 'cannot record guest process inventory'
			return 1
		fi
	done
	if [ "$process_excluded" -ne "$process_expected_excluded" ]; then
		error 'guest process exclusions changed during the snapshot'
		return 1
	fi
	if [ "$process_enumerated" -ne \
		"$((process_sampled + process_skipped + process_excluded))" ]; then
		error 'guest process inventory is incomplete'
		return 1
	fi
	capture_state_is_owned || {
		error 'guest baseline capture ownership changed during process collection'
		return 1
	}
	return 0
}

collect_processes() {
	proc_root=${AJO_BASELINE_PROC_ROOT:-/proc}
	if ! validate_root "$proc_root" || [ ! -d "$proc_root" ]; then
		error 'guest proc root is invalid'
		return 1
	fi
	if ! build_process_exclusions; then
		error 'cannot identify guest process snapshot exclusions'
		return 1
	fi
	process_attempt=1
	process_attempt_limit=3
	while true; do
		capture_process_snapshot || return 1
		if [ "$process_skipped" -eq 0 ] || \
			[ "$process_attempt" -ge "$process_attempt_limit" ]; then
			break
		fi
		process_attempt=$((process_attempt + 1))
	done
	if ! LC_ALL=C sort -n -k1,1 "$guest_scratch_io" > \
		"$guest_capture_io" 2>/dev/null; then
		error 'cannot sort guest process inventory'
		return 1
	fi
	capture_state_is_owned || {
		error 'guest baseline capture ownership changed while sorting processes'
		return 1
	}
	if ! {
		printf 'schema\tajo.baseline.processes.v2\n'
		printf 'pid\tppid\tname\trss_kib\tdisposition\treason\n'
		cat -- "$guest_capture_io"
		printf 'sampled_count\t%s\n' "$process_sampled"
		printf 'skipped_count\t%s\n' "$process_skipped"
		printf 'rss_sum_kib\t%s\n' "$process_rss_sum"
		printf 'excluded_count\t%s\n' "$process_excluded"
		printf 'excluded_rss_sum_kib\t%s\n' "$process_excluded_rss_sum"
	} > "$guest_scratch_io" 2>/dev/null; then
		error 'cannot finalize guest process inventory'
		return 1
	fi
	capture_state_is_owned || {
		error 'guest baseline capture ownership changed while finalizing processes'
		return 1
	}
	if ! swap_capture_streams; then
		error 'cannot publish guest process inventory'
		return 1
	fi
}

openrc_service_started() {
	service_query_name=$1
	service_status_separator=$(printf '\036X')
	service_status_separator=${service_status_separator%X}
	service_status_result=$(
		if rc-service "$service_query_name" status 2>&1; then
			service_status_result_code=0
		else
			service_status_result_code=$?
		fi
		printf '%s%s' "$service_status_separator" "$service_status_result_code"
	) || return 1
	service_status_code=${service_status_result##*"$service_status_separator"}
	service_status_output=${service_status_result%"$service_status_separator$service_status_code"}
	case $service_status_code in
		''|*[!0-9]*) return 1 ;;
	esac
	case $service_status_output in
		*"$service_status_separator"*) return 1 ;;
	esac
	service_status_state=$(printf '%s' "$service_status_output" | awk '
		NR == 1 && NF == 3 && $1 == "*" && $2 == "status:" &&
			($3 == "started" || $3 == "stopped") {
			print $3
			valid = 1
			next
		}
		{ invalid = 1 }
		END { if (NR != 1 || !valid || invalid) exit 1 }
	') || return 1
	case $service_status_code:$service_status_state in
		0:started) printf 'true\n' ;;
		3:stopped) printf 'false\n' ;;
		*) return 1 ;;
	esac
}

collect_services() {
	etc_root=${AJO_BASELINE_ETC_ROOT:-/etc}
	if ! validate_root "$etc_root" || [ ! -d "$etc_root/runlevels" ]; then
		error 'guest OpenRC runlevel root is invalid'
		return 1
	fi
	capture_state_is_owned || {
		error 'guest baseline capture ownership changed before service collection'
		return 1
	}
	if ! find "$etc_root/runlevels" -type l > "$guest_scratch_io" 2>/dev/null; then
		error 'cannot enumerate guest OpenRC service links'
		return 1
	fi
	capture_state_is_owned || {
		error 'guest baseline capture ownership changed while enumerating services'
		return 1
	}
	if ! LC_ALL=C sort "$guest_scratch_io" > "$guest_capture_io" 2>/dev/null; then
		error 'cannot sort guest OpenRC service links'
		return 1
	fi
	capture_state_is_owned || {
		error 'guest baseline capture ownership changed while sorting services'
		return 1
	}
	: > "$guest_scratch_io"
	service_link_count=0
	service_enabled_count=0
	service_started_count=0
	service_status_cache='|'
	while IFS= read -r service_link || [ -n "$service_link" ]; do
		service_relative=${service_link#"$etc_root/runlevels/"}
		[ "$service_relative" != "$service_link" ] || {
			error 'guest OpenRC service link escaped its root'
			return 1
		}
		service_runlevel=${service_relative%%/*}
		service_name=${service_relative#*/}
		case $service_runlevel in
			''|[!A-Za-z0-9]*|*[!A-Za-z0-9_.:-]*)
				error 'guest OpenRC service link has an invalid name'
				return 1
				;;
		esac
		case $service_name in
			''|[!A-Za-z0-9]*|*[!A-Za-z0-9_.:-]*|*/*)
				error 'guest OpenRC service link has unexpected depth'
				return 1
				;;
		esac
		service_link_identity=$(stat -c '%d:%i' "$service_link" 2>/dev/null) || {
			error 'guest OpenRC service link changed during collection'
			return 1
		}
		case $service_link_identity in
			''|*[!0-9:]*)
				error 'guest OpenRC service link has an invalid identity'
				return 1
				;;
		esac
		service_link_target=$(readlink "$service_link" 2>/dev/null) || {
			error 'guest OpenRC service link changed during collection'
			return 1
		}
		case $service_link_target in
			''|*'	'*|*'
'*)
				error 'guest OpenRC service link has an invalid target'
				return 1
				;;
		esac
		service_link_count=$((service_link_count + 1))
		if [ ! -L "$service_link" ]; then
			error 'guest OpenRC service link changed during collection'
			return 1
		elif [ ! -e "$service_link" ]; then
			service_enabled=false
			service_started=false
		else
			service_enabled=true
			case $service_status_cache in
				*"|$service_name=true|"*) service_started=true ;;
				*"|$service_name=false|"*) service_started=false ;;
				*)
					if ! rc-service --exists "$service_name" >/dev/null 2>&1; then
						error 'guest OpenRC service link does not resolve to a service'
						return 1
					fi
					service_started=$(openrc_service_started "$service_name") || {
						error 'guest OpenRC service status is invalid'
						return 1
					}
					service_cache_entry="${service_name}=${service_started}|"
					service_status_cache="${service_status_cache}${service_cache_entry}"
					service_enabled_count=$((service_enabled_count + 1))
					if [ "$service_started" = true ]; then
						service_started_count=$((service_started_count + 1))
					fi
					;;
				esac
		fi
		service_link_current_identity=$(stat -c '%d:%i' \
			"$service_link" 2>/dev/null) || {
			error 'guest OpenRC service link changed during collection'
			return 1
		}
		service_link_current_target=$(readlink "$service_link" 2>/dev/null) || {
			error 'guest OpenRC service link changed during collection'
			return 1
		}
		if [ "$service_link_current_identity" != "$service_link_identity" ] || \
			[ "$service_link_current_target" != "$service_link_target" ] || \
			{ [ "$service_enabled" = true ] && [ ! -e "$service_link" ]; } || \
			{ [ "$service_enabled" = false ] && [ -e "$service_link" ]; }; then
			error 'guest OpenRC service link changed during collection'
			return 1
		fi
		if ! printf '%s\t%s\t%s\t%s\n' \
			"$service_runlevel" "$service_name" "$service_enabled" \
			"$service_started" >> \
			"$guest_scratch_io" 2>/dev/null; then
			error 'cannot record guest OpenRC service inventory'
			return 1
		fi
	done < "$guest_capture_io"
	capture_state_is_owned || {
		error 'guest baseline capture ownership changed while recording services'
		return 1
	}
	if ! swap_capture_streams; then
		error 'cannot stage guest OpenRC service inventory'
		return 1
	fi
	if ! {
		printf 'schema\tajo.baseline.services.v1\n'
		printf 'runlevel\tservice\tenabled\tstarted\n'
		cat -- "$guest_capture_io"
		printf 'runlevel_link_count\t%s\n' "$service_link_count"
		printf 'enabled_service_count\t%s\n' "$service_enabled_count"
		printf 'started_service_count\t%s\n' "$service_started_count"
	} > "$guest_scratch_io" 2>/dev/null; then
		error 'cannot finalize guest OpenRC service inventory'
		return 1
	fi
	capture_state_is_owned || {
		error 'guest baseline capture ownership changed while finalizing services'
		return 1
	}
	if ! swap_capture_streams; then
		error 'cannot publish guest OpenRC service inventory'
		return 1
	fi
}

[ "$#" -eq 1 ] || usage 2
case $1 in
	filesystem|package-closures|packages|processes|services|world) command_name=$1 ;;
	-h|--help|help) usage 0 ;;
	*) usage 2 ;;
esac

	for required_command in awk cat df find grep id mktemp readlink rm rmdir sort stat; do
	command -v "$required_command" >/dev/null 2>&1 || {
		error "required command not found: $required_command"
		exit 1
	}
done
if [ "$command_name" = services ] && ! command -v rc-service >/dev/null 2>&1; then
	error 'required command not found: rc-service'
	exit 1
fi
if [ "$command_name" = package-closures ] && ! command -v apk >/dev/null 2>&1; then
	error 'required command not found: apk'
	exit 1
fi
trap cleanup_capture EXIT
trap 'exit_on_capture_signal 129' HUP
trap 'exit_on_capture_signal 130' INT
trap 'exit_on_capture_signal 143' TERM
create_capture_files || exit 1

case $command_name in
	filesystem) collect_filesystem ;;
	package-closures) collect_package_closures ;;
	packages) collect_packages ;;
	processes) collect_processes ;;
	services) collect_services ;;
	world) collect_world ;;
esac
emit_capture
