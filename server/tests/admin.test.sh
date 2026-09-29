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
mkdir -p "$fixture/src" "$fixture/packages/admin" "$outside" "$stubs"
cp "$root/src/admin.sh" "$fixture/src/admin.sh"
printf 'committed admin\n' > "$fixture/packages/admin/payload"
# Unpublished packages a program branch pins by file:.tarballs/ overrides:
# ignored by Git, so only the checkout has them, and the install needs them.
printf '.tarballs/\n' > "$fixture/.gitignore"
mkdir "$fixture/.tarballs"
printf 'packed\n' > "$fixture/.tarballs/package-1.0.0.tgz"
cat > "$stubs/uname" <<'EOF'
#!/bin/sh
printf 'Linux x86_64\n'
EOF
cat > "$stubs/pnpm" <<'EOF'
#!/bin/sh
case $1 in
	install) [ "$(cat .tarballs/package-1.0.0.tgz)" = packed ] ;;
	*) exit 0 ;;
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
chmod 0755 "$fixture/src/admin.sh" "$stubs/uname" "$stubs/pnpm" "$stubs/node"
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
	PATH=$stubs:$PATH exec sh "$fixture/src/admin.sh"
) > "$work/out" 2>&1 || status=$?
[ "$status" -eq 0 ] || { cat "$work/out" >&2; fail 'admin.sh refused a clean committed checkout'; }
admin_dir=$outside/ajo-admin-$commit
[ -f "$admin_dir/admin.oci" ] || fail 'admin.sh did not name the archive for the commit'
[ "$(cat "$admin_dir/admin.oci")" = 'committed admin' ] ||
	fail 'a replace ref changed the exported admin bytes'
(CDPATH='' cd -- "$admin_dir" && sha256sum -c checksums.sha256 >/dev/null) ||
	fail 'the admin checksum does not match its archive'
log 'the admin archive holds the commit it is named for, never a replace ref'
log 'the install finds the checkout'"'"'s ignored .tarballs'

log 'admin.sh contracts passed'
