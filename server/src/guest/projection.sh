#!/bin/sh
# Publish a complete public projection. The caller owns its single-writer lock.
publish() (
	projection_path=$1
	projection_dir=${projection_path%/*}
	[ -d "$projection_dir" ] && [ ! -L "$projection_dir" ] || exit 1
	[ ! -L "$projection_path" ] || exit 1
	[ ! -e "$projection_path" ] || [ -f "$projection_path" ] || exit 1
	projection_name=${projection_path##*/}
	projection_name=${projection_name%.tsv}
	projection_temp=$(mktemp "$projection_dir/.ajo.$projection_name.XXXXXX") || exit 1
	projection_identity=$(stat -c '%d:%i' "$projection_temp") || exit 1
	# Invoked only by the subshell's exit trap.
	# shellcheck disable=SC2329
	projection_cleanup() {
		projection_status=$?
		trap - EXIT
		if [ -e "$projection_temp" ] || [ -L "$projection_temp" ]; then
			[ ! -L "$projection_temp" ] &&
				[ "$(stat -c '%d:%i' "$projection_temp")" = "$projection_identity" ] || exit 1
			rm -f -- "$projection_temp" || exit 1
		fi
		exit "$projection_status"
	}
	trap projection_cleanup EXIT
	if ! printf '%s\n' "$2" > "$projection_temp" || ! chmod 0644 "$projection_temp"; then
		exit 1
	fi
	mv -f -- "$projection_temp" "$projection_path"
)
