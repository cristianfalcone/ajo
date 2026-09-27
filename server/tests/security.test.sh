#!/bin/sh
# Real APK transactions against an isolated usermode database and signed
# fixture repositories. Only host paths, service restart and secdb refresh
# are substituted; no packages or services on the test host are changed.
# shellcheck source=lib.sh
. "$(dirname -- "$0")/lib.sh"
for tool in apk openssl awk sed mktemp; do
	command -v "$tool" >/dev/null || fail "required command not found: $tool"
done
mkdir -p "$work/repo" "$work/empty"
openssl genrsa -out "$work/security-test-only.rsa" 2048 >/dev/null 2>&1
openssl rsa -in "$work/security-test-only.rsa" -pubout \
	-out "$work/security-test-only.rsa.pub" >/dev/null 2>&1
make_package() {
	pkg=$1 version=$2 origin=$3 dependency=$4
	set -- --info "name:$pkg" --info "version:$version" \
		--info "origin:$origin" --info arch:noarch
	[ -z "$dependency" ] || set -- "$@" --info "depends:$dependency"
	apk mkpkg "$@" --files "$work/empty" --sign-key "$work/security-test-only.rsa" \
		--output "$work/repo/$pkg-$version.apk" >/dev/null
}
for revision in 0 1 2; do
	make_package fixture-lib "1.0-r$revision" fixture ''
	make_package fixture-server "1.0-r$revision" fixture "fixture-lib=1.0-r$revision auxiliary>=1.0-r0"
	make_package auxiliary "1.0-r$revision" auxiliary ''
	make_package critical "1.0-r$revision" openssh ''
	make_package unrelated "1.0-r$revision" unrelated ''
done
apk --keys-dir "$work" mkndx --sign-key "$work/security-test-only.rsa" \
	--output "$work/repo/Packages.adb" "$work"/repo/*.apk >/dev/null
printf '%s\n' "$work/repo/Packages.adb" > "$work/repositories"
apk --keys-dir "$work" mkndx --sign-key "$work/security-test-only.rsa" \
	--output "$work/repo/base.adb" "$work"/repo/*-r0.apk >/dev/null
printf '%s\n' "$work/repo/base.adb" > "$work/base.repositories"
printf 'schema\tajo.security.state/v1\ngenerated\t1\nresult\tready\nreason\t\n' > "$work/clear"
export AJO_TEST_ROOT="$work/root" AJO_TEST_STATE="$work/security.tsv"
export AJO_TEST_CLEAR="$work/clear" AJO_TEST_RECHECK=ok AJO_TEST_NOOP=no
export AJO_TEST_REPOSITORY="$work/repo/Packages.adb"
real_apk=$(command -v apk)
export AJO_TEST_APK="$real_apk"

cp "$root/src/guest/security-update.sh" "$work/original"
[ -s "$work/original" ] || fail 'security updater is empty'
# The mirror substitutions isolate the network while preserving APK signature
# verification and the production command arguments, including world changes.
# shellcheck disable=SC2016
sed \
	-e "s@^state_path=.*@state_path=$AJO_TEST_STATE@" \
	-e "s@^installed_db=.*@installed_db=$AJO_TEST_ROOT/lib/apk/db/installed@" \
	-e "s@/etc/alpine-release@$work/alpine-release@g" \
	-e 's@https://dl-cdn.alpinelinux.org/alpine/$branch/main@$AJO_TEST_REPOSITORY@g' \
	-e 's@https://dl-cdn.alpinelinux.org/alpine/$branch/community@$AJO_TEST_REPOSITORY@g' \
	-e 's@/usr/local/libexec/ajo/security-check@security_recheck@g' \
	-e "s@/usr/local/libexec/ajo/lib.sh@$root/src/guest/lib.sh@" \
	"$work/original" > "$work/body"
cat > "$work/prelude" <<'PRELUDE'
apk() {
	for argument in "$@"; do
		if [ "$argument" = add ] && [ "$AJO_TEST_NOOP" = yes ]; then return 0; fi
	done
	"$AJO_TEST_APK" --root "$AJO_TEST_ROOT" "$@"
}
security_recheck() {
	[ "$AJO_TEST_RECHECK" != remaining ] || return 0
	[ "$AJO_TEST_RECHECK" = ok ] || return 1
	cp "$AJO_TEST_CLEAR" "$AJO_TEST_STATE"
}
rc-service() { return 0; }
PRELUDE
cat "$work/prelude" "$work/body" > "$work/update"
chmod +x "$work/update"
printf '3.24.1\n' > "$work/alpine-release"
reset_root() {
	if [ -e "$AJO_TEST_ROOT" ]; then
		[ ! -L "$AJO_TEST_ROOT" ] || fail 'test root became a symlink'
		rm -rf -- "$AJO_TEST_ROOT"
	fi
	mkdir -p "$AJO_TEST_ROOT/etc/apk/keys"
	cp "$work/security-test-only.rsa.pub" "$AJO_TEST_ROOT/etc/apk/keys/"
	"$real_apk" --root "$AJO_TEST_ROOT" --no-cache \
		--repositories-file "$work/base.repositories" add --initdb --usermode \
		fixture-server=1.0-r0 unrelated=1.0-r0 > "$work/install.log" 2>&1 ||
		{ cat "$work/install.log" >&2; fail 'cannot install the signed fixture baseline'; }
	cp "$work/clear" "$AJO_TEST_STATE"
	AJO_TEST_RECHECK=ok AJO_TEST_NOOP=no
}
finding() {
	printf 'finding\t%s\t1.0-r0\t%s\tCVE-2026-test\n' "$1" "$2" >> "$AJO_TEST_STATE"
}
run_update() {
	status=0
	sh "$work/update" > "$work/out" 2> "$work/err" || status=$?
}
version_of() {
	awk -v want="$1" '/^P:/ { pkg=substr($0,3) } /^V:/ && pkg == want { print substr($0,3) }' \
		"$AJO_TEST_ROOT/lib/apk/db/installed"
}
assert_failed() {
	[ "$status" -ne 0 ] || fail "$1 reported success"
	grep -Fq "$2" "$work/out" || { cat "$work/err" >&2; fail "$1 failed for the wrong reason"; }
}

reset_root
finding fixture 1.0-r1
finding fixture 1.0-r2
finding fixture 1.0-r1
run_update
[ "$status" -eq 0 ] || { cat "$work/err" >&2; fail 'installed subpackage update failed'; }
[ "$(version_of fixture-server)" = 1.0-r2 ] || fail 'server did not receive the highest fix'
[ "$(version_of fixture-lib)" = 1.0-r2 ] || fail 'installed sibling did not receive the same fix'
[ "$(version_of unrelated)" = 1.0-r0 ] || fail 'unrelated package was upgraded'
[ "$(version_of auxiliary)" = 1.0-r0 ] || fail 'satisfied dependency was needlessly upgraded'
grep -Fqx 'unrelated=1.0-r0' "$AJO_TEST_ROOT/etc/apk/world" || fail 'unrelated world pin changed'
! grep -Eq '^fixture([<=>]|$)' "$AJO_TEST_ROOT/etc/apk/world" || fail 'origin metapackage was added'
grep -Fqx 'applied_2' "$work/out" || fail 'success did not count actual outdated subpackages'
log 'signed APK transaction updates installed siblings and replaces only selected pins'

reset_root
finding fixture 1.0-r1
finding fixture 1.0-r9
run_update
assert_failed 'unavailable fixed version' failed_packages
[ "$(version_of fixture-server)" = 1.0-r0 ] || fail 'failed transaction changed installed version'
grep -Fqx 'fixture-server=1.0-r0' "$AJO_TEST_ROOT/etc/apk/world" || fail 'failed transaction changed world'
log 'unavailable fixes fail without changing packages or world'

reset_root
finding fixture 1.0-r2
rm "$AJO_TEST_ROOT/etc/apk/keys/security-test-only.rsa.pub"
run_update
assert_failed 'untrusted repository' failed_packages
[ "$(version_of fixture-server)" = 1.0-r0 ] || fail 'untrusted update changed installed version'
log 'repository signatures are required'

reset_root
finding fixture 1.0-r2
AJO_TEST_NOOP=yes
run_update
assert_failed 'false APK success' failed_readback
log 'installed-version readback catches a no-op success'

reset_root
finding fixture 1.0-r2
AJO_TEST_RECHECK=fail
run_update
assert_failed 'failed security refresh' failed_recheck
[ "$(version_of fixture-server)" = 1.0-r2 ] || fail 'refresh test did not exercise a real update'
log 'failed post-update security refresh is not reported as success'

reset_root
finding fixture 1.0-r2
AJO_TEST_RECHECK=remaining
run_update
assert_failed 'remaining security findings' failed_recheck
log 'remaining findings prevent a success result'

reset_root
"$real_apk" --root "$AJO_TEST_ROOT" --no-cache --repositories-file "$work/base.repositories" \
	add critical=1.0-r0 > "$work/install.log" 2>&1
finding openssh 1.0-r2
AJO_TEST_RECHECK=fail
run_update
assert_failed 'critical update with failed verification' failed_recheck_reboot_recommended
log 'reboot advice survives a failed post-update verification'

reset_root
finding missing-origin 1.0-r2
run_update
assert_failed 'missing installed origin' failed_origin_missing
log 'stale unknown origins fail closed'

reset_root
run_update
[ "$status" -eq 0 ] || fail 'empty fix set failed'
grep -Fqx no_findings "$work/out" || fail 'empty fix set did not report no_findings'
sed 's/result.ready/result\tdegraded/' "$work/clear" > "$AJO_TEST_STATE"
run_update
assert_failed 'degraded projection' failed_validation
log 'empty and degraded projections retain their distinct contracts'

reset_root
sed 's/^result.ready$/ready/' "$work/clear" > "$AJO_TEST_STATE"
run_update
assert_failed 'missing result field name' failed_validation
log 'malformed projection field names fail closed'

# security-check publishes a finding only with a fixed version in APK form: the
# secdb is unsigned, and the version becomes an argv element of the update.
# Only the secdb fetch and host paths are substituted.
# shellcheck disable=SC2016
sed \
	-e "s@^state_path=.*@state_path=$work/check.tsv@" \
	-e "s@^installed_db=.*@installed_db=$AJO_TEST_ROOT/lib/apk/db/installed@" \
	-e "s@/etc/alpine-release@$work/alpine-release@g" \
	-e "s@/usr/local/libexec/ajo/lib.sh@$root/src/guest/lib.sh@" \
	-e 's@/usr/bin/wget@secdb_fetch@' \
	"$root/src/guest/security-check.sh" > "$work/check.body"
cat > "$work/check.prelude" <<'PRELUDE'
secdb_fetch() {
	# wget -q -T 30 -t 2 -O <file> <url>
	case $8 in
		*/main.json) cp "$AJO_TEST_SECDB" "$7" ;;
		*) printf '{"packages":[]}\n' > "$7" ;;
	esac
}
PRELUDE
cat "$work/check.prelude" "$work/check.body" > "$work/check"
secdb() {
	printf '{"packages":[{"pkg":{"name":"fixture","secfixes":{"%s":["CVE-2026-test"],"0":["CVE-2026-none"]}}}]}\n' \
		"$1" > "$work/secdb.json"
}
export AJO_TEST_SECDB="$work/secdb.json"
reset_root
secdb 1.0-r1
sh "$work/check" > "$work/out" 2> "$work/err" || { cat "$work/err" >&2; fail 'security check failed'; }
grep -Fqx "$(printf 'finding\tfixture\t1.0-r0\t1.0-r1\tCVE-2026-test')" "$work/check.tsv" ||
	fail 'security check did not publish the applicable fix'
grep -Fqx "$(printf 'result\tready')" "$work/check.tsv" || fail 'security check did not publish ready'
secdb '1.0-r1;touch'
if sh "$work/check" > "$work/out" 2> "$work/err"; then fail 'a malformed fixed version was accepted'; fi
grep -Fqx "$(printf 'result\tdegraded')" "$work/check.tsv" || fail 'a malformed fixed version was not degraded'
! grep -q '^finding' "$work/check.tsv" || fail 'a malformed fixed version was published'
log 'security check publishes only APK-form fixed versions'
log 'security updater real-APK tests passed'
