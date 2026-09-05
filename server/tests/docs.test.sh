#!/bin/sh
# Check local links in publishable Markdown without accessing the network.
set -eu
export LC_ALL=C
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)
root=$(git -C "$here/.." rev-parse --show-toplevel)
work=$(mktemp -d /tmp/ajo-docs.XXXXXX)
identity=$(stat -c '%d:%i' "$work")
cleanup() {
	[ ! -L "$work" ] && [ "$(stat -c '%d:%i' "$work")" = "$identity" ] || return 1
	rm -rf -- "$work"
}
trap cleanup EXIT
fail() { printf '[ajo] [error] docs: %s\n' "$*" >&2; exit 1; }

git -C "$root" ls-files --cached --others --exclude-standard -- '*.md' > "$work/files"
checked=0
while IFS= read -r document; do
	[ -n "$document" ] || continue
	awk '
		BEGIN { ticks = sprintf("%c%c%c", 96, 96, 96) }
		function target(value) {
			sub(/^[[:space:]]+/, "", value)
			if (substr(value, 1, 1) == "<") {
				value = substr(value, 2)
				sub(/>.*/, "", value)
			} else sub(/[[:space:]].*/, "", value)
			if (value != "") print NR "\t" value
		}
		{
			line = $0
			trimmed = line
			sub(/^[[:space:]]+/, "", trimmed)
			if (index(trimmed, ticks) == 1 || index(trimmed, "~~~") == 1) {
				mark = substr(trimmed, 1, 3)
				if (fence == "") fence = mark
				else if (fence == mark) fence = ""
				next
			}
			if (fence != "") next
			if (line ~ /^\[[^]]+\]:[[:space:]]*/) {
				sub(/^\[[^]]+\]:[[:space:]]*/, "", line)
				target(line)
				next
			}
			while (match(line, /\]\(/)) {
				start = RSTART + 2
				depth = 1
				value = ""
				for (i = start; i <= length(line); i++) {
					character = substr(line, i, 1)
					if (character == "(") depth++
					if (character == ")") depth--
					if (depth == 0) break
					value = value character
				}
				if (depth != 0) break
				target(value)
				line = substr(line, i + 1)
			}
		}
	' "$root/$document" > "$work/links"
	tab=$(printf '\t')
	while IFS="$tab" read -r line target; do
		case $target in
			https://* | http://* | mailto:* | '#'* ) continue ;;
			/* | *://*) fail "$document:$line uses a nonportable local link: $target" ;;
		esac
		target=${target%%#*}
		target=${target%%\?*}
		[ -n "$target" ] || continue
		base=$root/${document%/*}
		[ "${document%/*}" != "$document" ] || base=$root
		[ -e "$base/$target" ] || fail "$document:$line missing target: $target"
		resolved=$(realpath "$base/$target") || fail "$document:$line cannot resolve: $target"
		case $resolved in "$root" | "$root"/*) ;; *) fail "$document:$line leaves the repository: $target" ;; esac
		relative=${resolved#"$root"/}
		if git -C "$root" check-ignore -q -- "$relative"; then
			fail "$document:$line links to ignored material unavailable in a clone: $target"
		fi
	done < "$work/links"
	checked=$((checked + 1))
done < "$work/files"
printf '[ajo] documentation links passed (%s Markdown files)\n' "$checked"
