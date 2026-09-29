#!/bin/sh
# Prepare the admin's OCI archive from the committed source, outside the
# network-less image builder: a frozen install of the commit, kit build sealing
# with the pinned engine pair, and the deploy plugin's archive writer. The
# result, ajo-admin-<commit>/ with admin.oci and checksums.sha256, is written
# into the current directory, where build.sh takes it for the same commit.
set -eu

LC_ALL=C
export LC_ALL

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)
repo_root=${script_dir%/*}

error() {
	printf '[ajo] [error] %s\n' "$1" >&2
}

die() {
	error "$1"
	exit 1
}

# Git on the checkout with no system, global or hook configuration and no
# replace refs, as build.sh reads it: the exported tree is the commit's own.
source_git() {
	env -i \
		HOME=/nonexistent \
		LC_ALL=C \
		PATH="$PATH" \
		GIT_CONFIG_NOSYSTEM=1 \
		GIT_CONFIG_GLOBAL=/dev/null \
		GIT_NO_REPLACE_OBJECTS=1 \
		git \
		-c "safe.directory=$repo_root" \
		-c core.hooksPath=/dev/null \
		-c core.fsmonitor=false \
		-C "$repo_root" "$@"
}

case $#:${1:-} in
	0:) ;;
	1:-h | 1:--help)
		printf '%s\n' \
			'[ajo] Usage: admin.sh' \
			'[ajo]' \
			'[ajo] Prepare ajo-admin-<commit>/ in the current directory from the' \
			'[ajo] committed source. Requires Linux x64, Node 22.18 or newer,' \
			'[ajo] pnpm and Git.'
		exit 0
		;;
	*)
		error 'admin.sh takes no arguments'
		exit 2
		;;
esac

# ajo-engine-compiler, which seals the admin, is published for Linux x64 only.
[ "$(uname -sm)" = 'Linux x86_64' ] || die 'sealing the admin requires Linux x64'
for tool in git node pnpm tar sha256sum; do
	command -v "$tool" >/dev/null 2>&1 || die "required command is unavailable: $tool"
done
# The archive writer is TypeScript that Node runs by stripping types.
node -e 'const [major, minor] = process.versions.node.split(".").map(Number)
process.exit(major > 22 || (major === 22 && minor >= 18) ? 0 : 1)' ||
	die 'Node 22.18 or newer is required'

[ -z "$(source_git status --porcelain=v1 --untracked-files=all)" ] ||
	die 'source must be fully committed before preparing the admin'
commit=$(source_git rev-parse --verify 'HEAD^{commit}') ||
	die 'cannot resolve source commit'
output_parent=$(pwd -P) || die 'cannot resolve the output directory'
output=$output_parent/ajo-admin-$commit
[ ! -e "$output" ] && [ ! -L "$output" ] || die "admin archive already exists: $output"

umask 077
work=$(mktemp -d "${TMPDIR:-/tmp}/ajo-admin.XXXXXX") ||
	die 'cannot create the private admin workspace'
stage=
trap 'rm -rf -- "$work" ${stage:+"$stage"}' EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

printf '[ajo] preparing the admin from %s\n' "$commit"
mkdir "$work/source"
source_git archive --format=tar -o "$work/source.tar" "$commit" ||
	die 'cannot export the committed source'
tar -xf "$work/source.tar" -C "$work/source" || die 'cannot unpack the committed source'
# Unpublished packages pinned by file:.tarballs/ overrides are ignored by Git;
# the committed lockfile records their integrity, which the frozen install checks.
if [ -d "$repo_root/.tarballs" ]; then
	cp -R -- "$repo_root/.tarballs" "$work/source/.tarballs" ||
		die 'cannot copy the package tarballs'
fi
cd "$work/source"
# Dependency install scripts never run: the build needs none of them.
pnpm install --frozen-lockfile --ignore-scripts >&2 || die 'cannot install the locked dependencies'
pnpm --filter admin exec kit build >&2 || die 'cannot build the admin'
cd packages/admin
node --input-type=module -e '
import { writeFileSync } from "node:fs"
import { archive } from "../ajo-kit-server/src/image.ts"
writeFileSync(process.argv[1], archive())
' "$work/admin.oci" || die 'cannot write the admin archive'

stage=$(mktemp -d "$output_parent/.ajo-admin.XXXXXX") ||
	die 'cannot stage the admin archive'
if ! mv -- "$work/admin.oci" "$stage/admin.oci" ||
	! (CDPATH='' cd -- "$stage" && sha256sum admin.oci > checksums.sha256) ||
	! chmod 0644 "$stage/admin.oci" "$stage/checksums.sha256" ||
	! chmod 0755 "$stage"
then
	die 'cannot stage the admin archive'
fi
# Create-only: -n leaves an archive that appeared meanwhile, and the stage.
mv -T -n -- "$stage" "$output" && [ ! -e "$stage" ] ||
	die "cannot publish the admin archive: $output"
stage=
printf '[ajo] admin archive: %s\n' "$output"
