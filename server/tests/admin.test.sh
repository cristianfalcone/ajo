#!/bin/sh
# shellcheck source=lib.sh
. "$(dirname -- "$0")/lib.sh"

for required_command in cat chmod cp git mkdir sha256sum tar; do
	command -v "$required_command" >/dev/null 2>&1 ||
		fail "required command not found: $required_command"
done

# A committed checkout whose admin package is one file. The stub toolchain
# installs and builds nothing, and its archive writer packs that file from the
# exported source, so admin.oci holds exactly the bytes Git exported.
fixture=$work/source
outside=$work/outside
stubs=$work/bin
mkdir -p "$fixture/server/src" "$fixture/packages/admin" "$fixture/packages/ajo-kit" "$outside" "$stubs"
cp "$root/src/admin.sh" "$fixture/server/src/admin.sh"
printf 'committed admin\n' > "$fixture/packages/admin/payload"
printf '{"name":"ajo-kit"}\n' > "$fixture/packages/ajo-kit/package.json"
printf 'lockfileVersion: 9.0\n' > "$fixture/pnpm-lock.yaml"
cat > "$stubs/uname" <<'EOF'
#!/bin/sh
printf 'Linux x86_64\n'
EOF
cat > "$stubs/pnpm" <<'EOF'
#!/bin/sh
case $1 in
	install) [ -f pnpm-lock.yaml ] && [ -f packages/ajo-kit/package.json ] ;;
	--filter) [ "$2" = admin ] && [ "$3" = run ] && [ "$4" = build ] ;;
	*) exit 1 ;;
esac
EOF
cat > "$stubs/node" <<'EOF'
#!/bin/sh
case $1 in
	-e) exit 0 ;;
	--input-type=module) cat payload > "$4" ;;
	*) exit 1 ;;
esac
EOF
chmod 0755 "$fixture/server/src/admin.sh" "$stubs/uname" "$stubs/pnpm" "$stubs/node"
git -C "$fixture" init -q
git -C "$fixture" add -A
git -C "$fixture" -c user.email=fixture@test -c user.name=fixture commit -qm fixture
commit=$(git -C "$fixture" rev-parse HEAD)

# A replace ref swaps the committed payload's blob. The checkout stays clean,
# since its index still names the committed blob, but a Git that honours
# replace refs would export the substitute under the commit's name.
blob=$(git -C "$fixture" rev-parse HEAD:packages/admin/payload)
substitute=$(printf 'substituted admin\n' | git -C "$fixture" hash-object -w --stdin)
git -C "$fixture" replace "$blob" "$substitute"

status=0
(
	CDPATH='' cd -- "$outside"
	PATH=$stubs:$PATH exec sh "$fixture/server/src/admin.sh"
) > "$work/out" 2>&1 || status=$?
[ "$status" -eq 0 ] || { cat "$work/out" >&2; fail 'admin.sh refused a clean committed checkout'; }
admin_dir=$outside/ajo-admin-$commit
[ -f "$admin_dir/admin.oci" ] || fail 'admin.sh did not name the archive for the commit'
[ "$(cat "$admin_dir/admin.oci")" = 'committed admin' ] ||
	fail 'a replace ref changed the exported admin bytes'
(CDPATH='' cd -- "$admin_dir" && sha256sum -c checksums.sha256 >/dev/null) ||
	fail 'the admin checksum does not match its archive'
log 'the admin archive holds the commit it is named for, never a replace ref'
log 'the install exports the monorepo root lockfile and workspace packages'

log 'admin.sh contracts passed'
