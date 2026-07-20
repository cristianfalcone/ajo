#!/bin/sh
set -eu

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

[ "$#" -eq 0 ] || {
	error 'usage: ./check.sh'
	exit 2
}

for required_command in ash shellcheck git sort; do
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

if ! script_files=$(git -C "$repo_root" ls-files --cached --others --exclude-standard -- '*.sh'); then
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

run_check 'git diff --check failed' \
	git -C "$repo_root" diff --check || exit 1
run_check 'git diff --cached --check failed' \
	git -C "$repo_root" diff --cached --check || exit 1

log 'static checks passed'
