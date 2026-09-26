#!/bin/sh
# Public projection publication: complete bytes, fixed mode and failure preservation.
# shellcheck source=lib.sh
. "$(dirname -- "$0")/lib.sh"
[ -f "$root/src/guest/projection.sh" ] || fail 'shared publisher is missing'
# shellcheck source=../src/guest/projection.sh
. "$root/src/guest/projection.sh"
target=$work/apps.tsv
publish "$target" 'first complete record' || fail 'first publication failed'
[ "$(cat "$target")" = 'first complete record' ] || fail 'published bytes differ'
[ "$(stat -c '%a' "$target")" = 644 ] || fail 'published mode differs'
publish "$target" 'second complete record' || fail 'replacement failed'
[ "$(cat "$target")" = 'second complete record' ] || fail 'replacement bytes differ'
printf '[ajo] projection publication and replacement passed\n'

# Substitute only the OS rename operation; exercise the real publisher.
if (
	# shellcheck disable=SC2329
	mv() { return 1; }
	publish "$target" 'uncommitted record'
); then fail 'failed rename was reported as success'; fi
[ "$(cat "$target")" = 'second complete record' ] || fail 'failed rename changed the old record'
for residue in "$work"/.ajo.*; do
	[ ! -e "$residue" ] || fail 'failed rename left a temporary projection'
done
printf '[ajo] failed publication preserves the old record without residue\n'

mkdir "$work/directory"
if publish "$work/directory" 'not a directory member'; then fail 'directory destination was accepted'; fi
[ -z "$(ls -A "$work/directory")" ] || fail 'publication wrote inside a directory destination'
ln -s "$target" "$work/link.tsv"
if publish "$work/link.tsv" 'not a link target'; then fail 'symlink destination was accepted'; fi
[ -L "$work/link.tsv" ] || fail 'publication replaced a rejected symlink'
printf '[ajo] non-file destinations are rejected without mutation\n'

# Run every real producer with only external collection and filesystem paths substituted.
mkdir "$work/bin" "$work/data" "$work/state"
cat > "$work/bin/podman" <<'PODMAN'
#!/bin/sh
set -eu
[ "${AJO_PROJECTION_FAIL:-0}" -eq 0 ] || exit "$AJO_PROJECTION_FAIL"
if [ "${AJO_PROJECTION_HOLDS:-0}" -eq 1 ] && [ "${1-}" = ps ]; then
	printf 'demo\tlocalhost/demo:v2\trunning\tcreated\tUp\n'
	printf 'demo.ajo-legacy-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\tlocalhost/demo:v1\texited\tcreated\tExited\n'
fi
PODMAN
chmod 0755 "$work/bin/podman"
# Collection is immediate in this fixture; do not retain a timeout watchdog/lock.
cat > "$work/bin/timeout" <<'TIMEOUT'
#!/bin/sh
shift
exec "$@"
TIMEOUT
chmod 0755 "$work/bin/timeout"
for family in apps data images; do
	mkdir "$work/state/$family"
	sed \
		-e "s|/var/lib/ajo-state/$family|$work/state/$family|g" \
		-e "s|/var/lib/ajo-data|$work/data|g" \
		-e "s|. /usr/local/libexec/ajo/projection.sh|. \"$root/src/guest/projection.sh\"|" \
		"$root/src/guest/$family-projection.sh" > "$work/$family.sh"
	if [ "$family" = apps ]; then AJO_PROJECTION_HOLDS=1; export AJO_PROJECTION_HOLDS; fi
	PATH="$work/bin:$PATH" sh "$work/$family.sh" || fail "$family producer failed"
	projection=$work/state/$family/$family.tsv
	if [ "$family" = apps ]; then
		grep -Fq "app$(printf '\t')demo$(printf '\t')" "$projection" || fail 'ordinary App disappeared with hold filtering'
		! grep -Fq '.ajo-legacy-' "$projection" || fail 'private legacy hold entered shared projection'
		unset AJO_PROJECTION_HOLDS
	fi
	grep -Fqx "result$(printf '\t')ready" "$projection" || fail "$family did not publish ready"
	[ "$(stat -c '%a' "$projection")" = 644 ] || fail "$family published wrong permissions"
	if [ "$family" = data ]; then rmdir "$work/data"; fi
	AJO_PROJECTION_FAIL=1 PATH="$work/bin:$PATH" sh "$work/$family.sh" || fail "$family degraded collection failed"
	grep -Fqx "result$(printf '\t')degraded" "$projection" || fail "$family retained stale ready state"
	for residue in "$work/state/$family"/.ajo.*; do
		[ ! -e "$residue" ] || fail "$family left a temporary record"
	done
done
printf '[ajo] apps/data/images producers publish ready and degraded records through the shared writer\n'

# A measuring producer that fails downgrades coverage even when it printed a total.
mkdir -p "$work/data/demo/sub"
printf 'kept\n' > "$work/data/demo/file"
printf 'kept\n' > "$work/data/demo/sub/file"
PATH="$work/bin:$PATH" sh "$work/data.sh" || fail 'data producer failed on a healthy leaf'
counted=$(awk -F '\t' '$1 == "data" && $2 == "demo" { print $3, $5, $7 }' "$work/state/data/data.tsv")
[ "$counted" = "$(printf '. 3 complete\nfile 0 complete\nsub 1 complete')" ] ||
	fail "a healthy leaf was counted as: $counted"
cat > "$work/du" <<'DU'
#!/bin/sh
for path do :; done
printf '4\t%s\n' "$path"
exit 1
DU
cat > "$work/find" <<'FIND'
#!/bin/sh
case $* in *-maxdepth*) exec /bin/busybox find "$@" ;; esac
exit 1
FIND
for producer in du find; do
	cp "$work/$producer" "$work/bin/$producer"
	chmod 0755 "$work/bin/$producer"
	PATH="$work/bin:$PATH" sh "$work/data.sh" || fail "data producer failed beside a failing $producer"
	coverage=$(awk -F '\t' '$1 == "data" && $2 == "demo" && $3 == "." { print $7 }' "$work/state/data/data.tsv")
	[ "$coverage" = partial ] || fail "a failing $producer left the leaf coverage $coverage"
	rm -f "$work/bin/$producer"
done
printf '[ajo] data counts a healthy leaf and turns partial when du or find fails\n'
