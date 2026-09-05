#!/bin/sh
# Private source inventory used by the image builder and its contract tests.
source_identity() (
	[ -f "$1" ] && [ ! -L "$1" ] || return 1
	[ "$(readlink -f "$1")" = "$1" ] || return 1
	stat -c '%d:%i:%u:%g:%a:%f' "$1"
)

# Filesystem identities detect replacement but must not affect material identity.
source_content() {
	printf '%s\n' "$1" | cut -f 1,2
}

source_inventory() (
	set -eu
	inventory_root=$1
	inventory_file=$inventory_root/src/providers/digitalocean.sources
	[ -f "$inventory_file" ] && [ ! -L "$inventory_file" ] || return 1
	inventory_paths=$(cat "$inventory_file") || return 1
	printf '%s\n' "$inventory_paths" | awk '
		$0 !~ /^src\/[A-Za-z0-9_.\/-]+$/ || /\/\.\.?\// || /\/\// || /\/$/ { exit 1 }
		NR > 1 && $0 <= previous { exit 1 }
		{ previous=$0 }
		END { if (!NR) exit 1 }
	' || return 1
	printf '%s\n' "$inventory_paths" | grep -Fxq 'src/providers/digitalocean.sources' || return 1
	while IFS= read -r inventory_name; do
		inventory_path=$inventory_root/$inventory_name
		inventory_identity=$(source_identity "$inventory_path") || return 1
		inventory_hash=$(sha256sum "$inventory_path") || return 1
		[ "$(source_identity "$inventory_path")" = "$inventory_identity" ] || return 1
		printf '%s\t%s\t%s\n' "${inventory_hash%% *}" "$inventory_name" "$inventory_identity"
	done <<EOF
$inventory_paths
EOF
)
