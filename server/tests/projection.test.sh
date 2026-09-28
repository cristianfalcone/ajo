#!/bin/sh
# Public projection publication: complete bytes, fixed mode and failure preservation.
# shellcheck source=lib.sh
. "$(dirname -- "$0")/lib.sh"
# shellcheck source=../src/guest/lib.sh
. "$root/src/guest/lib.sh"
target=$work/apps.tsv
tab=$(printf '\t')
publish "$target" ajo.test/v1 ready '' "row${tab}first" || fail 'first publication failed'
[ "$(sed 2d "$target")" = "$(printf 'schema\tajo.test/v1\nresult\tready\nreason\t\nrow\tfirst')" ] ||
	fail 'published bytes differ'
grep -Eq "^generated${tab}[1-9][0-9]*\$" "$target" || fail 'publication has no generation time'
[ "$(stat -c '%a' "$target")" = 644 ] || fail 'published mode differs'
publish "$target" ajo.test/v1 degraded collection_failed || fail 'replacement failed'
[ "$(sed 2d "$target")" = "$(printf 'schema\tajo.test/v1\nresult\tdegraded\nreason\tcollection_failed')" ] ||
	fail 'a projection without rows differs'
printf '[ajo] projection publication and replacement passed\n'

# Substitute only the OS rename operation; exercise the real publisher.
cp "$target" "$work/previous"
if (
	# shellcheck disable=SC2329
	mv() { return 1; }
	publish "$target" ajo.test/v1 ready '' uncommitted
); then fail 'failed rename was reported as success'; fi
cmp -s "$target" "$work/previous" || fail 'failed rename changed the old record'
for residue in "$work"/.ajo.*; do
	[ ! -e "$residue" ] || fail 'failed rename left a temporary projection'
done
printf '[ajo] failed publication preserves the old record without residue\n'

# Run the real producers with only external collection and filesystem paths substituted.
mkdir "$work/bin" "$work/data" "$work/state"
cat > "$work/bin/podman" <<'PODMAN'
#!/bin/sh
set -eu
[ "${AJO_PROJECTION_FAIL:-0}" -eq 0 ] || exit "$AJO_PROJECTION_FAIL"
[ "${1-}" != ps ] || printf 'demo\tlocalhost/demo:v2\trunning\tcreated\tUp\n'
PODMAN
chmod 0755 "$work/bin/podman"
# Collection is immediate in this fixture; do not retain a timeout watchdog/lock.
cat > "$work/bin/timeout" <<'TIMEOUT'
#!/bin/sh
shift
exec "$@"
TIMEOUT
chmod 0755 "$work/bin/timeout"
relocate() {
	sed \
		-e "s|/var/lib/ajo-state|$work/state|g" \
		-e "s|/var/lib/ajo-data|$work/data|g" \
		-e "s|. /usr/local/libexec/ajo/lib.sh|. \"$root/src/guest/lib.sh\"|" \
		"$root/src/guest/$1.sh" > "$work/$1.sh"
}
relocate projections
mkdir "$work/state/apps" "$work/state/data" "$work/state/images"
PATH="$work/bin:$PATH" sh "$work/projections.sh" apps images || fail 'the apps and images producers failed'
PATH="$work/bin:$PATH" sh "$work/projections.sh" data || fail 'the data producer failed'
grep -Fq "app${tab}demo${tab}" "$work/state/apps/apps.tsv" || fail 'an App is missing from its projection'
for family in apps data images; do
	projection=$work/state/$family/$family.tsv
	grep -Fqx "result${tab}ready" "$projection" || fail "$family did not publish ready"
	[ "$(stat -c '%a' "$projection")" = 644 ] || fail "$family published wrong permissions"
done
rmdir "$work/data"
AJO_PROJECTION_FAIL=1 PATH="$work/bin:$PATH" sh "$work/projections.sh" apps images data ||
	fail 'degraded collection failed'
for family in apps data images; do
	grep -Fqx "result${tab}degraded" "$work/state/$family/$family.tsv" || fail "$family retained stale ready state"
	for residue in "$work/state/$family"/.ajo.*; do
		[ ! -e "$residue" ] || fail "$family left a temporary record"
	done
done
printf '[ajo] apps/data/images producers publish ready and degraded records through the shared writer\n'

# A measuring producer that fails downgrades coverage even when it printed a total.
mkdir -p "$work/data/demo/sub"
printf 'kept\n' > "$work/data/demo/file"
printf 'kept\n' > "$work/data/demo/sub/file"
PATH="$work/bin:$PATH" sh "$work/projections.sh" data || fail 'data producer failed on a healthy leaf'
counted=$(awk -F '\t' '$1 == "data" && $2 == "demo" { print $3, $5, $7 }' "$work/state/data/data.tsv")
[ "$counted" = "$(printf '. 3 complete\nfile 0 complete\nsub 1 complete')" ] ||
	fail "a healthy leaf was counted as: $counted"
# The App owns its leaf and its dates: an epoch or pre-1970 mtime is published
# as absence, which the admin admits, instead of a value that rejects the file.
touch -d @0 "$work/data/demo/file"
touch -d '1960-01-01 00:00:00' "$work/data/demo"
PATH="$work/bin:$PATH" sh "$work/projections.sh" data || fail 'data producer failed on tenant-set dates'
dated=$(awk -F '\t' '$1 == "data" && $2 == "demo" && $3 != "sub" { print $3, $6 }' "$work/state/data/data.tsv")
[ "$dated" = "$(printf '. -\nfile -')" ] || fail "tenant-set dates were published as: $dated"
touch "$work/data/demo" "$work/data/demo/file"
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
	PATH="$work/bin:$PATH" sh "$work/projections.sh" data || fail "data producer failed beside a failing $producer"
	coverage=$(awk -F '\t' '$1 == "data" && $2 == "demo" && $3 == "." { print $7 }' "$work/state/data/data.tsv")
	[ "$coverage" = partial ] || fail "a failing $producer left the leaf coverage $coverage"
	rm -f "$work/bin/$producer"
done
printf '[ajo] data counts a healthy leaf and turns partial when du or find fails\n'

# The port registry: 8080 belongs to the admin alone, whenever it arrives;
# every other name takes the lowest free port from 8081, the same port for
# life until a release frees it.
relocate port
mkdir "$work/state/ports"
registry=$work/state/ports/ports.tsv
port() { sh "$work/port.sh" "$@"; }
[ "$(port claim demo)" = 8081 ] || fail 'a first non-admin claim took the host port'
[ "$(port claim admin)" = 8080 ] || fail 'the admin did not take the host port'
[ "$(port claim preview.demo)" = 8082 ] || fail 'a new claim did not take the next free port'
[ "$(port claim preview.demo)" = 8082 ] || fail 'a repeated claim changed the port'
port release preview.demo || fail 'a preview could not release its claim'
[ "$(port claim other)" = 8082 ] || fail 'a released port was not reused'
port claim staging.demo > /dev/null
if port rename demo 2>/dev/null; then fail 'an unknown verb was accepted'; fi
[ "$(awk -F '\t' '$1 == "port" { print $2, $3 }' "$registry")" = \
	"$(printf 'demo 8081\nadmin 8080\nother 8082\nstaging.demo 8083')" ] ||
	fail 'the registry rows differ'
grep -Fqx "schema${tab}ajo.ports.state/v1" "$registry" || fail 'the registry lost its schema'
# A registry that breaks the rule is refused unchanged, and a full range never
# falls back to the host port.
refused() {
	publish "$registry" ajo.ports.state/v1 ready '' "$2" || fail 'cannot seed a stale registry'
	cp "$registry" "$work/stale"
	if port claim "$1" > /dev/null 2>&1; then fail "$3"; fi
	cmp -s "$registry" "$work/stale" || fail 'a refused claim changed the registry'
}
refused admin "port${tab}admin${tab}8081" 'the admin kept a port off the host port'
refused admin "port${tab}demo${tab}8080" 'the admin claimed around an App on the host port'
refused demo "port${tab}demo${tab}8080" 'an App kept the host port'
refused demo "$(awk 'BEGIN { for (port = 8081; port <= 9079; port++) printf "port\tapp%d\t%d\n", port, port }')" \
	'a full range fell back to the host port or past its end'
# Memory, never the range, bounds the Apps on a host: a name past the first
# twenty ports claims the next one.
publish "$registry" ajo.ports.state/v1 ready '' \
	"$(awk 'BEGIN { print "port\tadmin\t8080"; for (port = 8081; port <= 8099; port++) printf "port\tapp%d\t%d\n", port, port }')" ||
	fail 'cannot seed a registry of twenty claims'
[ "$(port claim demo)" = 8100 ] || fail 'a twenty-first claim was refused'
printf '[ajo] the port registry keeps 8080 for the admin, claims stable ports and releases on request\n'
