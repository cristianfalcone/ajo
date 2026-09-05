#!/bin/sh
# Private source inventory used by the image builder and its contract tests.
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
		[ -f "$inventory_path" ] && [ ! -L "$inventory_path" ] || return 1
		[ "$(readlink -f "$inventory_path")" = "$inventory_path" ] || return 1
		inventory_hash=$(sha256sum "$inventory_path") || return 1
		printf '%s\t%s\n' "${inventory_hash%% *}" "$inventory_name"
	done <<EOF
$inventory_paths
EOF
)
