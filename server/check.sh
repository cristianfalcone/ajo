#!/bin/sh
set -eu
export LC_ALL=C

log() {
	printf '[ajo] %s\n' "$*"
}

error() {
	printf '[ajo] [error] %s\n' "$*" >&2
}

emit_error_lines() {
	while IFS= read -r line || [ -n "$line" ]; do
		printf '[ajo] [error] %s\n' "$line" >&2
	done
}

run_check() {
	label=$1
	shift
	if check_output=$("$@" 2>&1); then
		return 0
	fi

	error "$label"
	if [ -n "$check_output" ]; then
		printf '%s\n' "$check_output" | emit_error_lines
	fi
	return 1
}

cleanup_scan_error() {
	cleanup_status=$?
	trap - EXIT HUP INT TERM
	set +e

	case ${scan_error_file:-} in
		/tmp/ajo-check-errors.*)
			scan_error_suffix=${scan_error_file#/tmp/ajo-check-errors.}
			case $scan_error_suffix in
				''|*/*)
					error 'refusing to remove an unexpected scanner temporary file'
					[ "$cleanup_status" -ne 0 ] || cleanup_status=1
					;;
				*)
					if ! rm -f -- "$scan_error_file"; then
						error 'cannot remove scanner temporary file'
						[ "$cleanup_status" -ne 0 ] || cleanup_status=1
					fi
					;;
			esac
			;;
		*)
			error 'refusing to remove an unexpected scanner temporary file'
			[ "$cleanup_status" -ne 0 ] || cleanup_status=1
			;;
	esac

	exit "$cleanup_status"
}

reset_scan_error() {
	if ! : 2>/dev/null > "$scan_error_file"; then
		error 'cannot reset scanner diagnostics'
		return 1
	fi
}

capture_scan_output() {
	scan_label=$1
	allow_no_match=$2
	shift 2
	reset_scan_error || return 1

	if scan_output=$("$@" 2>"$scan_error_file"); then
		scan_status=0
	else
		scan_status=$?
	fi

	if [ -s "$scan_error_file" ]; then
		error "$scan_label"
		return 1
	fi

	case $scan_status in
		0)
			[ -z "$scan_output" ] || printf '%s\n' "$scan_output"
			return 0
			;;
		1)
			[ "$allow_no_match" = yes ] && return 0
			;;
	esac

	error "$scan_label"
	return 1
}

scan_secret_content() {
	scan_scope=$1
	case $scan_scope in
		index) scope_option=--cached ;;
		worktree) scope_option=--untracked ;;
		*)
			error 'invalid secret scan scope'
			return 1
			;;
	esac

	set -- git -c core.quotePath=false -C "$repo_root"
	set -- "$@" grep --full-name --no-color --no-textconv
	set -- "$@" -a -i -l -E "$scope_option"
	[ "$scan_scope" = index ] || set -- "$@" --exclude-standard
	set -- "$@" -e "$private_signature"
	set -- "$@" -e "$digitalocean_signature"
	set -- "$@" -e "$cloudflare_signature"
	set -- "$@" -e "$github_signature"
	set -- "$@" -e "$npm_signature"
	set -- "$@" -e "$assignment_signature"

	capture_scan_output "secret content scan failed: $scan_scope" yes "$@" --
}

scan_secret_path_content() {
	publishable_paths=$(capture_scan_output 'publishable filename enumeration failed' no git -c core.quotePath=false -C "$repo_root" ls-files --cached --others --exclude-standard) || return 1

	reset_scan_error || return 1
	if grep -a -i -E -e "$private_signature" -e "$digitalocean_signature" -e "$cloudflare_signature" -e "$github_signature" -e "$npm_signature" -e "$assignment_signature" >/dev/null 2>"$scan_error_file" <<EOF
$publishable_paths
EOF
	then
		path_scan_status=0
	else
		path_scan_status=$?
	fi

	if [ -s "$scan_error_file" ] || [ "$path_scan_status" -gt 1 ]; then
		error 'publishable filename content scan failed'
		return 1
	fi
	if [ "$path_scan_status" -eq 0 ]; then
		error 'secret material detected in a publishable filename'
		return 1
	fi
}

scan_secret_filenames() {
	set -- git -c core.quotePath=false -C "$repo_root"
	set -- "$@" ls-files --cached --others --exclude-standard --
	set -- "$@" ':(icase)id_rsa' ':(icase,glob)**/id_rsa'
	set -- "$@" ':(icase)id_dsa' ':(icase,glob)**/id_dsa'
	set -- "$@" ':(icase)id_ecdsa' ':(icase,glob)**/id_ecdsa'
	set -- "$@" ':(icase)id_ecdsa_sk' ':(icase,glob)**/id_ecdsa_sk'
	set -- "$@" ':(icase)id_ed25519' ':(icase,glob)**/id_ed25519'
	set -- "$@" ':(icase)id_ed25519_sk' ':(icase,glob)**/id_ed25519_sk'
	set -- "$@" ':(icase)*.ppk' ':(icase)*.p12' ':(icase)*.pfx'
	capture_scan_output 'secret filename scan failed' no "$@"
}

[ "$#" -eq 0 ] || {
	error 'usage: ./check.sh'
	exit 2
}

for required_command in ash shellcheck git grep mktemp rm sort; do
	command -v "$required_command" >/dev/null 2>&1 || {
		error "required command not found: $required_command"
		exit 1
	}
done

case $0 in
	*/*) script_dir=${0%/*} ;;
	*) script_dir=. ;;
esac
script_dir=$(CDPATH='' cd -- "$script_dir" && pwd -P) || {
	error 'cannot resolve repository directory'
	exit 1
}

if ! repo_root=$(git -C "$script_dir" rev-parse --show-toplevel 2>&1); then
	error 'cannot resolve Git repository root'
	printf '%s\n' "$repo_root" | emit_error_lines
	exit 1
fi

if [ "$script_dir" != "$repo_root" ]; then
	error "check.sh must live at the repository root: $repo_root"
	exit 1
fi

umask 077
scan_error_file=$(mktemp /tmp/ajo-check-errors.XXXXXX) || {
	error 'cannot create scanner temporary file'
	exit 1
}
case $scan_error_file in
	/tmp/ajo-check-errors.*)
		scan_error_suffix=${scan_error_file#/tmp/ajo-check-errors.}
		case $scan_error_suffix in
			''|*/*)
				error 'unexpected scanner temporary file'
				exit 1
				;;
		esac
		;;
	*)
		error 'unexpected scanner temporary file'
		exit 1
		;;
esac
trap cleanup_scan_error EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

header_left='-----BE'
header_right='GIN '
ssh2_left='---- BE'
ssh2_right='GIN SSH2 ENCRYPTED PRIVATE KEY ----'
putty_prefix='PuTTY-User-'
age_prefix='AGE-SECRET-'
do_prefix='do'
cf_prefix=cf
gh_prefix=gh
npm_prefix=np
double_quote='"'

# Fragmented signatures let the gate scan its own source without allowlists.
private_signature="${header_left}${header_right}((OPENSSH|RSA|DSA|EC|ENCRYPTED) )?PRIVATE KEY-----"
private_signature="$private_signature|${ssh2_left}${ssh2_right}"
private_signature="$private_signature|${header_left}${header_right}PGP PRIVATE KEY BLOCK-----"
private_signature="$private_signature|${putty_prefix}Key-File-[23]:|${age_prefix}KEY-1"
digitalocean_signature="${do_prefix}[por]_v1_[[:alnum:]_-]{20,}"
cloudflare_signature="${cf_prefix}(k|ut|at)_[[:alnum:]_-]{20,}"
github_signature="${gh_prefix}[pousr]_[[:alnum:]_.-]{20,}|${gh_prefix}ithub_pat_[[:alnum:]_-]{20,}"
npm_signature="${npm_prefix}m_[[:alnum:]_-]{20,}"
assignment_names='api[[:space:]_-]*(key|token)|access[[:space:]_-]*token'
assignment_names="$assignment_names|auth[[:space:]_-]*token|client[[:space:]_-]*secret"
assignment_names="$assignment_names|private[[:space:]_-]*key|token"
assignment_names="$assignment_names|secret([[:space:]_-]*(access[[:space:]_-]*)?key)?"
assignment_names="$assignment_names|password|passwd"
assignment_prefix='[[:alnum:]_.-]*'
assignment_signature="(^|[^[:alnum:]])${assignment_prefix}($assignment_names)[[:space:]'$double_quote]*[:=]"
secret_value_char='[!#-&(-~]'
assignment_signature="${assignment_signature}[[:space:]'$double_quote]*${secret_value_char}${secret_value_char}{23,}"

scan_secret_path_content || exit 1
indexed_secret_paths=$(scan_secret_content index) || exit 1
worktree_secret_paths=$(scan_secret_content worktree) || exit 1
filename_secret_paths=$(scan_secret_filenames) || exit 1

if [ -n "$indexed_secret_paths$worktree_secret_paths$filename_secret_paths" ]; then
	if ! secret_paths=$(printf '%s\n%s\n%s\n' "$indexed_secret_paths" "$worktree_secret_paths" "$filename_secret_paths" | LC_ALL=C sort -u); then
		error 'cannot sort secret scan results'
		exit 1
	fi
	while IFS= read -r secret_path; do
		[ -n "$secret_path" ] || continue
		error "secret material detected: $secret_path"
	done <<EOF
$secret_paths
EOF
	exit 1
fi

if ! script_files=$(git -c core.quotePath=false -C "$repo_root" ls-files --cached --others --exclude-standard -- '*.sh'); then
	error 'cannot enumerate shell scripts'
	exit 1
fi

if [ -n "$script_files" ]; then
	if ! script_files=$(printf '%s\n' "$script_files" | LC_ALL=C sort); then
		error 'cannot sort shell scripts'
		exit 1
	fi

	while IFS= read -r script_file; do
		run_check "ash -n failed: $script_file" \
			ash -n "$repo_root/$script_file" || exit 1
		run_check "ShellCheck failed: $script_file" \
			shellcheck --shell=dash "$repo_root/$script_file" || exit 1
	done <<EOF
$script_files
EOF
fi

# check.sh is in this list like everything else. It was not, and test/check.sh
# stopped running without anyone noticing -- the gate that guards every other
# contract was the one subject whose own contract test nothing executed.
contract_tests='
check.sh
test.test.sh
inputs.test.sh
build.test.sh
hostimage-release.test.sh
measure.test.sh
guest-metrics.test.sh
smoke.test.sh
canary.test.sh
deploy.test.sh
baseline-verify.test.sh
baseline.test.sh'
for contract_test in $contract_tests; do
	contract_path=$repo_root/test/$contract_test
	[ -f "$contract_path" ] && [ ! -L "$contract_path" ] || {
		error "required contract test is unavailable: $contract_test"
		exit 1
	}
	run_check "contract test failed: $contract_test" \
		ash "$contract_path" || exit 1
done

check_floor() {
	floor_path=$repo_root/test/floor.tsv
	[ -f "$floor_path" ] && [ ! -L "$floor_path" ] || {
		printf 'safety floor contract is unavailable: test/floor.tsv\n'
		return 1
	}

	floor_status=0
	floor_rows=0
	# The `|| [ -n "$kind" ]` is not decoration: without it a last row written
	# without a trailing newline is read into the variables and then silently
	# dropped, so the floor would shrink by one row and still pass.
	while IFS='	' read -r kind id tier state evidence trigger rest ||
		[ -n "$kind" ]
	do
		[ "$kind" = floor ] || continue
		floor_rows=$((floor_rows + 1))

		case $state in
		armed)
			if [ -z "$evidence" ] || [ "$evidence" = '-' ]; then
				printf '%s: armed row names no evidence\n' "$id"
				floor_status=1
			elif [ ! -f "$repo_root/$evidence" ] ||
				[ -L "$repo_root/$evidence" ]
			then
				printf '%s: evidence is not a regular file: %s\n' "$id" "$evidence"
				floor_status=1
			elif ! floor_evidence=$(git -c core.quotePath=false \
				-C "$repo_root" ls-files --cached --others \
				--exclude-standard -- "$evidence")
			then
				printf '%s: cannot enumerate evidence: %s\n' "$id" "$evidence"
				floor_status=1
			elif [ -z "$floor_evidence" ]; then
				# armed_requires says "never ignored local context", and nothing
				# checked it: the old test was `-e`, satisfied by anything on
				# disk, including `ai/`, which does not survive a clone. A row
				# armed on a file nobody else can read is armed on nothing.
				printf '%s: evidence is not publishable: %s\n' "$id" "$evidence"
				floor_status=1
			fi
			;;
		deferred)
			if [ -z "$trigger" ] || [ "$trigger" = '-' ]; then
				printf '%s: %s row names no trigger\n' "$id" "$state"
				floor_status=1
			fi
			;;
		*)
			printf '%s: unknown state: %s\n' "$id" "$state"
			floor_status=1
			;;
		esac

		if [ -z "$tier" ] || [ -z "$rest" ]; then
			printf '%s: row is missing a tier or a description\n' "$id"
			floor_status=1
		fi
	done <"$floor_path"

	if [ "$floor_rows" -eq 0 ]; then
		printf 'safety floor contract declares no rows\n'
		floor_status=1
	fi

	return "$floor_status"
}

run_check 'safety floor contract failed' check_floor || exit 1

run_check 'git diff --check failed' \
	git -C "$repo_root" diff --check || exit 1
run_check 'git diff --cached --check failed' \
	git -C "$repo_root" diff --cached --check || exit 1

log 'static checks passed'
