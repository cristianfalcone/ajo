# Development

Use Node for App tooling and a disposable Alpine builder for Linux work.
Do not run privileged image or boot tests on a workstation that holds other work.

## JavaScript workspace

Use the Node minimum declared in the package manifests and the exact pnpm
version in [package.json](../package.json).

~~~sh
pnpm install --frozen-lockfile
pnpm dev
pnpm typecheck
pnpm test
pnpm build
~~~

Tests belong to their package. Run one suite with, for example:

~~~sh
pnpm --filter admin exec vitest run tests/security-action.test.ts
pnpm --filter backup test
~~~

The admin consumes published ajo-kit packages. Do not replace them with sibling
workspace sources: the repository also verifies its behavior as a package consumer.
Until a version is published, [pnpm-workspace.yaml](../pnpm-workspace.yaml)
overrides it with its packed tarball, `file:.tarballs/<package>-<version>.tgz`,
and the lockfile records each tarball's integrity. `.tarballs/` is not
committed: before installing, fill it from an ajo-kit checkout of the same
branch with `pnpm repack:sync <this checkout>`, which packs those packages,
copies them here and refreshes the lockfile.

### Engine artifacts

kit build prepares .ajo/client, .ajo/server and .ajo/compiler.json, then seals
them into dist/ajo with the installed ajo-engine-compiler:

~~~sh
pnpm --filter admin build
~~~

The admin's [package.json](../packages/admin/package.json) pins `ajo-engine` and
`ajo-engine-compiler` at one exact version as optional dependencies, and the
lockfile records their integrity. pnpm installs them on Linux x64 and skips them
elsewhere, where kit build stages without sealing; they run no install scripts.
When bumping the pin, check that each package's PIN and SHA256SUMS match the
ajo-js release.

### The admin archive

The HostImage ships the admin. [admin.sh](../src/admin.sh) prepares its OCI
archive from the committed HEAD, outside the network-less image builder, on a
Linux x64 machine with Git, Node 22.18 or newer and pnpm (the engine pair only
installs there): it exports the commit, reading Git as build.sh does (without
system or global configuration, hooks or replace refs), adds the checkout's
`.tarballs/` when there is one, installs it with the frozen lockfile and no
dependency install scripts, seals the admin with kit build and writes the
archive with the deployment plugin's
[writer](../packages/ajo-kit-server/src/image.ts). The result,
`ajo-admin-<commit>/` with admin.oci and its checksums.sha256, lands in the
current directory:

~~~sh
./src/admin.sh
~~~

build.sh takes the archive prepared for the commit it builds from its own
current directory, so move that directory next to the builder's checkout when
the two machines differ. The image phase installs the archive only if it
matches the recorded SHA-256, and the manifest records it as `admin_sha256`.

### Deployment plugin

In [ajo-kit-server](../packages/ajo-kit-server), `src/commands.ts` owns the
deploy command: the App and host names, the host's credential directory, branch
selection, the build through kit and the outcome and its codes. `src/image.ts`
writes the OCI archive, `src/upload.ts` owns the HTTPS upload and receipt flow,
and `deploy.sh` the SSH transport. `src/host/` owns `kit host`: `index.ts` the
commands, `release.ts` the signed release channel and its cache, `local.ts` the
local host in QEMU and its metadata, `digitalocean.ts` the DigitalOcean host,
`ready.ts` the host-key pin, SSH and claim link both share, `update.ts` the
admin update, `ca.ts` and `acme.ts` the local CA. The host's `src/guest/app-deploy.sh`
and `src/guest/app-launch.sh` own replacement, readiness and runtime hardening;
the client does not duplicate their runtime flags.

~~~sh
pnpm --filter ajo-kit-server typecheck
pnpm --filter ajo-kit-server test
~~~

`tests/commands.test.ts` runs every command, kit's and the plugin's, through the
kit entry of the `ajo-kit` devDependency with `--json` and one failure each, and
checks the one JSON document, its code and next step. It is skipped while that
devDependency is older than the plugin's `ajo-kit` peer range, because an older
kit's runner cannot load the plugin. The release that publishes ajo-kit 0.5.0
replaces its tarball override with `ajo-kit@0.5.0` in `minimumReleaseAgeExclude`
of [pnpm-workspace.yaml](../pnpm-workspace.yaml) in the same change; without
that entry pnpm's one-day wait refuses the new kit.

Pack it with pnpm. The prepack build compiles `src/` into `dist/`, and the root
packing adapter ([.pnpmfile.cjs](../.pnpmfile.cjs)) points the packed
`kit.commands` at `dist/commands.js`, so the tarball needs no TypeScript loading
from `node_modules`. Workspace command registration keeps using source, checked
for Node-compatible erasable syntax. The tarball contains the compiled CLI,
`deploy.sh`, the pinned `allowed_signers` and `LLMs.md`; it does not include a HostImage, the admin, the engine or the
compiler.

## Alpine builder

Provision the tools required by the build's preflight on a dedicated disposable
Alpine host. Image work requires root, namespaces, qemu-img/qemu-nbd, partition
and ext4 tools, GNU tar, Git, GPG and BusyBox. Boot tests additionally need KVM,
qemu-system-x86_64, PHP and an SSH client. The shell gate needs ash, ShellCheck,
APK v3, OpenSSL, jq and the OpenSSH server (sshd and ssh-keygen), which checks
the sealed sshd configuration.

Check source for the exact requirements: preflight reports missing tools and
never installs them. Load the NBD module before image builds:

~~~sh
doas modprobe nbd max_part=16
~~~

Machine-specific VM creation, SSH pins and sync scripts may exist under an
ignored local ai directory. They are conveniences, not required source inputs.
A clone can use any prepared disposable Alpine builder satisfying preflight.

### Input cache

[inputs.conf](../src/inputs.conf) selects the base release, mirror and trust
roots. [The profile](../src/providers/digitalocean.conf) selects direct packages.
Only inputs.sh writes the package lock.

~~~sh
doas mkdir -p /var/cache/ajo-inputs
doas ./src/inputs.sh lock --cache /var/cache/ajo-inputs
doas unshare -n ./src/inputs.sh verify --cache /var/cache/ajo-inputs
~~~

[inputs.lock](../src/inputs.lock) has one tab-separated row per input:
`name sha256 size url`. The name is the input's path in the staged mirror, such
as `main/x86_64/<package>.apk`; the cache holds each file under its SHA-256.
Each name is a relative path without empty, `.` or `..` components and appears
once, the only `keys/` row is the APK key inputs.conf pins, because apk
trusts every file in that directory, and the `ncopa.asc` row carries the release
key SHA-256 inputs.conf pins.

lock uses the network and changes inputs.lock; use it only for an intentional
dependency refresh. It checks both keys against their pins in inputs.conf, the
minirootfs signature against the pinned release key fingerprint and every APK
index and package signature against the pinned APK key. verify checks the
existing cache offline: it checks every lock row first, copies each locked input
out of the cache (a regular file, never a link), checks its size and SHA-256,
repeats the signature checks and installs the profile roots into a scratch root
whose package set must equal the lock. Its `/etc/apk/keys` must be a real
directory of regular files, narrowed to the pinned APK key with its pinned
SHA-256. materialize does the same into the image root: one exact, empty mount
outside the cache, owned by root with mode 0700 or 0755, which may hold only a
root-owned lost+found with mode 0700. Every action refuses a cache that root
does not own or that group or others can write.

Keep a verified copy of the exact signed repository indexes with the package
cache and lock before removing a builder. Upstream `APKINDEX.tar.gz` files change
in place; retaining package archives alone cannot reproduce an existing lock.
An intentional input refresh must show its package changes and pass the same
signature, offline verification, image and boot gates as a new build.

## Verification

| Change | Required checks |
| --- | --- |
| Documentation | Relative-link check and git diff --check |
| Admin or package JavaScript | Relevant package tests, typecheck, admin build when its graph changes |
| Host scripts or deployment | ./check.sh in the Alpine builder |
| Image assembly, first boot or security isolation | Clean-source image build and the full QEMU smoke test |
| Engine backup behavior | Package harness with the pinned engine/compiler and its declared prerequisites |

The shell gate checks secrets, ash syntax, ShellCheck, executable contracts and
documentation links. Its fixtures use local fake providers or isolated signed
APK repositories; it neither boots images nor accesses cloud accounts. It runs
every tests/*.test.sh; each sources tests/lib.sh for strict mode, messages and
a private work directory removed on exit.

Guest programs are real shell files and are linted individually. Build tests
check that the image takes exactly the committed src, refuses a committed
symlink and installs every src/guest file. Input tests run the real lock, cache
and toolchain checks. Release tests sign a release directory with a throwaway
key and refuse changed data, another namespace, an unpinned key and checksums
that name another directory. A new guest file gets its row in the install
table of [digitalocean.sh](../src/providers/digitalocean.sh).

~~~sh
./check.sh
./src/admin.sh
doas ./src/build.sh
./tests/smoke.sh <release-directory>
~~~

The admin archive and the image build require a clean, committed checkout
and build its HEAD commit. For pre-commit testing, commit the candidate in a
disposable checkout: the manifest then names that commit, not a published
project commit.

The smoke harness checks the release's checksums, boots copy-on-write
overlays of its raw image and covers the recorded release, independent host
identities, reboot persistence, filesystem growth, ingress, the admin install
(also after a boot cut off before it) and failure paths. It is intentionally
separate from the shell gate. A QEMU result is not live-provider evidence.

## Change discipline

Keep a change cohesive. Test behavior and security contracts rather than prose
or incidental source layout. For a regression, establish a failure first and
make sure its test fails for the intended reason.

Preserve unrelated changes. Review the whole diff before committing; stage
only the intended paths. On Windows, explicitly preserve executable mode for
new shell files. Use LF, BusyBox ash-compatible syntax and quoted expansions.

Comments explain a purpose, invariant or non-obvious constraint. Put deployment
chronology in a dated local receipt and product architecture in its guide.
Remove obsolete claims instead of appending another correction below them.
Keep product status and future acceptance criteria in [Roadmap](roadmap.md),
including the scope of completed evidence and the conditions for deferred work.

After VM work, remove only verified task-owned files, preserve other snapshots
and credentials, and report physical-host and guest free space separately.
