#!/bin/sh
# Own one newly created test directory; never clean up a pre-existing world.
WORLD_ROOT=
WORLD_ID=

claim_world() {
	[ -z "$WORLD_ID" ] || return 1
	case $1 in /*) ;; *) return 1 ;; esac
	if [ -e "$1" ] || [ -L "$1" ]; then
		printf '[ajo] [error] test world already exists: %s\n' "$1" >&2
		return 1
	fi
	mkdir -m 0755 -- "$1" || return 1
	WORLD_ROOT=$(realpath "$1") || return 1
	WORLD_ID=$(stat -c '%d:%i' "$WORLD_ROOT") || return 1
}

release_world() {
	[ -n "$WORLD_ID" ] || return 0
	if [ -L "$WORLD_ROOT" ] || [ "$(stat -c '%d:%i' "$WORLD_ROOT" 2>/dev/null)" != "$WORLD_ID" ]; then
		printf '[ajo] [error] test world identity changed; preserving %s\n' "$WORLD_ROOT" >&2
		return 1
	fi
	awk -v root="$WORLD_ROOT" '
		$5 == root || index($5, root "/") == 1 { mounted=1 }
		END { exit mounted ? 1 : 0 }
	' /proc/self/mountinfo || {
		printf '[ajo] [error] test world contains mounts; preserving %s\n' "$WORLD_ROOT" >&2
		return 1
	}
	rm -rf -- "$WORLD_ROOT" || return 1
	WORLD_ROOT=
	WORLD_ID=
}
