#!/bin/sh
set -eu
export LC_ALL=C

error() {
	printf '[ajo] [error] %s\n' "$*" >&2
}

show_usage() {
	prefix=$1
	printf '%s%s\n' \
		"$prefix" 'usage: ./tests/test.sh check' \
		"$prefix" '       ./tests/test.sh --help'
}

usage_error() {
	show_usage '[ajo] [error] ' >&2
	exit 2
}

dispatch() {
	target=$1
	shift
	[ -f "$target" ] && [ ! -L "$target" ] && [ -x "$target" ] || {
		error 'required executable is unavailable'
		exit 1
	}
	exec "$target" "$@"
}

if [ "$#" -eq 1 ] && [ "$1" = --help ]; then
	show_usage '[ajo] '
	exit 0
fi

[ "$#" -ge 1 ] || usage_error
subcommand=$1
case $subcommand in
	check)
		[ "$#" -eq 1 ] || usage_error
		target_name=../check.sh
		set --
		;;
	*)
		usage_error
		;;
esac

case $0 in
	*/*) script_dir=${0%/*} ;;
	*) script_dir=. ;;
esac
script_dir=$(CDPATH='' cd -- "$script_dir" && pwd -P) || {
	error 'cannot resolve test command directory'
	exit 1
}
dispatch "$script_dir/$target_name" "$@"
