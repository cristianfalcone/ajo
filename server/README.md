# ajo-server

`ajo-server` builds a compact Alpine Linux host image for Ajo Apps.
DigitalOcean is the only active modernization slice; the repository is still
pre-release.

Dated claims below carry the label they were recorded under. `[LIVE]` means
observed on real infrastructure on that date; a local build, a QEMU boot, or a
mock never borrows the word.

> [!CAUTION]
> The current image is not production-ready. It has been built, booted, and
> exercised end to end a handful of times, by one operator, in single-session
> canaries that were deleted afterwards. There is no durable signing identity,
> no backup or restore path, no host replacement or rollback, and no certificate
> has ever been issued by a production authority.

## Support status

| Area | Current state |
| --- | --- |
| DigitalOcean | Active sealed local build, plus single-session live canaries deleted in the same session. No supported release channel or deployment yet. |
| AWS, Azure, GCP | Removed on 2026-07-27. They were frozen, untested, and violated two of this project's own tier-A rules; `git log` has them. |
| Alpine | 3.24.1 inputs are locked, independently verifiable, and consumed by the DigitalOcean build without network access. |
| Booting | `test/smoke.sh` boots a built release under QEMU eight times per run. QEMU evidence is not live-provider evidence. |
| First boot | Implemented. The `ajo-first-boot` OpenRC service establishes host identity, Owner access, storage growth, the ingress vhost, and the metadata seal, and fails closed. `cloud-init` is not installed. |
| Public TLS | The image configures `acme-client` against Let's Encrypt **staging**, baked at build time. Issuance and renewal against a real authority is `[LIVE]` evidence only; there is no local proof of a successful renewal. |
| Cloud operations | `packages/ajo-kit-server/deploy.sh` puts one App on one reachable host; `canary/` adds one DNS record, erases recorded resources by ID, and verifies the account. There is no provision, image upload, replacement, or rollback command. |

## Current image

The DigitalOcean profile builds an x86_64 BIOS-bootable qcow2: a single GPT
partition named `root` holding ext4 on a 2 GiB virtual disk, booted by extlinux,
published bzip2-compressed. The guest is a 112-package closure grown from twenty
reviewed roots: BusyBox, OpenRC, `linux-virt`, OpenSSH **server only**, doas,
Podman, iptables, nginx, `acme-client`, `wget`, `ifupdown-ng`, `sfdisk`,
`partx`, `e2fsprogs-extra`, `syslinux`, and the base layout packages.

The root account is locked. One operator account, `ajo-ops` at UID/GID 1000, has
no usable password, `doas` to root, and the subuid/subgid ranges rootless Podman
needs. No SSH host key, no `machine-id`, and no authorized key is baked in; the
build fails closed if it finds any of them, or an unlocked password, or the SSH
client.

nginx ships with a default-deny only: an unknown `Host` or a direct-IP request
gets `444` on port 80 and a refused handshake on 443. The vhost that accepts is
rendered at first boot, because its name can only come from the metadata
service.

The image does not configure Cloudflare, backups, or the Ajo control plane, and
it carries no application.

```mermaid
flowchart LR
    conf["inputs.conf"] --> lockcmd["inputs.sh lock"]
    lockcmd --> lock["inputs.lock"]
    lockcmd --> cache[("content-addressed cache")]
    cli["build.sh digitalocean"] --> image["providers/digitalocean.sh"]
    lock --> image
    cache --> image
    image --> release["release directory"]
    release --> smoke["test/smoke.sh in QEMU"]
```

## Sealed Alpine inputs

`inputs.conf` is the single reviewed source for Alpine 3.24.1, its trust roots,
and the twenty direct packages of the DigitalOcean profile. `inputs.lock`
records the exact base artifact, signed indexes, the complete 112-package
closure, hashes, repositories, and apk-tools v3 toolchain.

From the dedicated disposable Alpine builder, create or refresh the lock with
network access:

```sh
doas mkdir -p /var/cache/ajo-inputs
doas ./inputs.sh lock digitalocean --cache /var/cache/ajo-inputs
```

The cache path must be absolute, canonical, different from `/`, owned by the
invoking root user, and not writable by group or world. The command accepts only
HTTPS provenance, verifies the reviewed release and APK trust roots, signatures
and checksums, publishes each blob create-only under its SHA-256 identity,
materializes the complete package set with scripts and triggers, and publishes
the lock last. Changing the lock is a reviewed supply-chain update.

Verify the committed lock entirely from that cache:

```sh
doas unshare -n ./inputs.sh verify --cache /var/cache/ajo-inputs
```

The network namespace is an external proof that no mirror is consulted.
`verify` also asks apk-tools to disable network access, reconstructs a clean
root, executes package scripts and triggers, and checks Alpine identity,
toolchain, and the exact installed inventory.

The remaining two subcommands are what the image build uses:
`inputs.sh materialize digitalocean --cache DIR --root DIR [--bundle FILE]`
reconstructs the sealed root directly into the mounted image and emits the
provenance bundle, and `inputs.sh verify-bundle FILE --sha256 SHA256` checks
that bundle independently. `lock` is the only subcommand that touches the
network.

## Build

Use a dedicated disposable Alpine host with root access and every dependency
already installed: `qemu-img` and `qemu-nbd` with the `nbd` module loaded and
`max_part` configured, `sfdisk`, `partx`, `e2fsprogs` and `e2fsprogs-extra`,
GNU tar, `git`, `gpg`, and BusyBox at `/bin/busybox`. The build enumerates the
whole set in preflight and aborts naming what is missing. The cache must already
be populated by `inputs.sh lock`.

```sh
doas ./build.sh digitalocean
```

The build needs no network. `providers/digitalocean.sh` re-executes itself inside a
private mount and network namespace and refuses to continue if a route survives,
so the image is assembled from the content-addressed cache and nothing else. It
does not upload an image or contact DigitalOcean or Cloudflare.

`build.sh` also refuses to build from a dirty tree: source provenance comes from
Git, so each build iteration costs a commit.

The command publishes a release **directory** in the current directory, named
`ajo-digitalocean-` plus the first sixteen hex characters of a build identity
derived from the source commit, the module hashes, the lock, and the builder
environment. It contains:

```text
image.qcow2.bz2
inputs.bundle
manifest.tsv
inputs.lock
checksums.sha256
checksums.sha512
```

`manifest.tsv` reports `host_contract_ready true`, along with the source
provenance, deterministic UUIDs, root filesystem usage, package count, and a
GNU-tar tree digest of the finished root.

`build.sh` never installs or removes a package on your machine: its dependency
handling is preflight only, and it aborts naming what is missing. Provision the
toolchain yourself.

`digitalocean` is the only target. `aws`, `azure`, `gcp` and `all` are rejected,
and a test holds them rejected so they cannot return by accident.

## Read-only host measurement

`measure.sh` emits one deterministic text snapshot:

```sh
./measure.sh host
./measure.sh --help
```

Schema `ajo.metrics.host.v2` includes capture epoch, kernel and Alpine release,
uptime, logical CPU count, `MemTotal`, `MemAvailable`, sampled and skipped
process counts, approximate summed `VmRSS`, root filesystem totals, installed
APK package count, and OpenRC runlevel-link count. It gathers and validates the
complete snapshot before writing stdout.

The collector intentionally excludes hostnames, addresses, process identities
and arguments, environments, memory maps, boot IDs, cgroup paths, and secrets.
`MemAvailable` is an estimate; summed `VmRSS` can count shared pages more than
once; OpenRC links do not prove that services are running; package count does
not measure dependency or byte cost; and `df` does not expose reserved blocks
directly.

Invalid usage exits `2`. An operational or validation failure exits `1`, emits
one generic prefixed error, and leaves stdout empty. JSON and format aliases are
not supported.

## Local gate

Run the repository gate without root:

```sh
./test/test.sh check
```

`check.sh`:

- scans publishable paths and content for common private keys and credentials;
- parses every publishable shell script with BusyBox `ash`;
- runs ShellCheck using the `dash` shell contract;
- runs every black-box contract suite in `test/` — the gate itself, the CLI
  adapter, sealed inputs, the image build, release signing, host and guest
  measurement, the boot harness, the canary tooling, deploy v0, and the baseline
  runner and verifier;
- verifies the safety-floor contract in `test/floor.tsv`: every armed row must
  name publishable evidence that exists — a path Git would hand a stranger, not
  a file that happens to be on the author's disk — and every deferred row must
  name a trigger;
- checks staged and unstaged diffs for whitespace errors.

It enumerates with `git ls-files --cached --others`, so untracked work is
covered without committing first.

It accepts no arguments, never installs dependencies, and boots nothing.

## Boot smoke test

`test/smoke.sh` is the only thing in this repository that boots an image. It
takes a release directory produced by `build.sh` and runs it under QEMU with
512 MiB and one vCPU against a local PHP metadata fixture:

```sh
./test/smoke.sh ./ajo-digitalocean-0123456789abcdef
```

It boots eight times per run — clone A, clone B, clone A again, and five fault
clones — and needs KVM, `qemu-system-x86_64`, `php`, and an SSH client. It is
deliberately outside `check.sh`: there is nothing for it to boot until a release
exists.

What the three healthy boots must satisfy:

- OpenRC starts, the root filesystem checks clean, `eth0` obtains a DHCP lease,
  and the serial login prompt appears;
- first boot reports `ready`, and clone A and clone B report **different**
  `machine-id` and host-key fingerprints while clone A preserves its own across
  a reboot;
- clone A, whose container was enlarged before boot, grows its root filesystem
  exactly once and reports the verified no-op on reboot; unexpanded clone B
  reports the no-op immediately;
- the metadata route is sealed for the operator uid on **each** of them, the
  reboot included, after access is reported and never before.

The five fault boots each degrade with the expected reason, publish no
`access-ready` and no `host-ready`, leave the metadata route unsealed so the
next boot can retry, and never let OpenRC start sshd. Across all eight boots the
observed metadata request set must be exactly the three allowlisted leaves —
`id`, `hostname`, `public-keys` — and never user-data.

One boot is also held open over loopback, because a serial log cannot judge
everything: the Owner key from the metadata fixture logs in, root does not, the
server offers `publickey` and nothing else, an unknown `Host` and a direct-IP
request get no response line while the named one answers, `crond` is running
with the daily renewal hook, and the renewal wrapper **fails closed** against an
unreachable authority without reloading nginx.

That last case is the failure half only. A successful renewal — `acme-client`
exiting 0, nginx reloaded, the next certificate served — has no local proof and
remains a deferred gate.

This is QEMU evidence. It is not evidence that DigitalOcean boots the same
artifact.

## Deploy and canary tooling

`packages/ajo-kit-server/deploy.sh` is deploy v0. It copies one OCI archive to
a reachable host over SSH, loads it with `podman load` so the host trusts no
remote repository, runs it bound to loopback only, and reports success only
once the App answers — not merely once the container starts. It refuses to
replace a running App, and it will not accept an untrusted host key on your
behalf. Whether the container is rootless depends on the account in
`<user@host>`, which goes to `ssh` untouched; nothing here checks the remote
uid.

```sh
sh packages/ajo-kit-server/deploy.sh <oci-archive> <ssh-key> <user@host> <app-name>
```

The script is owned by `ajo-kit-server`, a workspace package that registers a
`kit deploy` command through ajo-kit's plugin discovery: it builds an App's
`Containerfile` with podman, saves the OCI archive, and hands it to the script
above. The repository is a pnpm workspace; `packages/admin` is the
administration App an `ajo-server` host runs as its first tenant. Neither
package takes part in building the HostImage.

`canary/` is the erase-and-prove half of a live session. `cleanup.sh` deletes
only resources whose IDs were written to a state file; there is no path from a
name, a tag, or "everything matching" to a delete. `verify.sh` is a separate
read-only pass, because a delete that silently did nothing is indistinguishable
from one that worked. `dns.sh` adds a single A record inside the one zone it
resolves for itself, and refuses any name outside it.

Nothing here creates a Droplet or uploads an image. The canary suite runs
against a fake `doctl` and the deploy suite against a fake `ssh` and `scp`, so
the local gate never touches an account or a host.

## DigitalOcean baseline

From a clean checkout in the dedicated Alpine builder:

```sh
doas ./test/test.sh baseline digitalocean --output /tmp/ajo-baseline-evidence
```

The baseline is one cohesive local transaction:

1. run the repository gate as the non-root `doas` operator who owns the
   checkout;
2. record the exact commit and tree, then build from a private `git archive`;
3. build the image **twice** under network isolation and verify each build;
4. compare the two results for structural equivalence, allowing difference only
   in the three nondeterministic manifest fields declared in advance;
5. verify that the build leaves NBD, mount, and temporary-resource state
   unchanged, and the builder host byte-for-byte unchanged;
6. exercise the offline signing chain — trust roots, hash-chained trust bundle,
   release signature, and anti-rollback high-water mark — with an ephemeral
   test-only identity minted per run;
7. evaluate budgets, write `commit.tsv` last in the root-owned output, verify
   it, remove the private build session, and then transfer the complete
   directory to the non-root operator.

> [!IMPORTANT]
> The baseline does **not** boot the image. It proves the artifact was assembled
> hermetically and reproducibly, and says nothing about whether it gets a DHCP
> lease, accepts SSH, or grows its filesystem. `test/smoke.sh` is what checks
> those, separately and against a release you already built.

The build artifact and qcow2 remain inside the private session and are removed
after measurement. Use `build.sh` directly when a local image output is
required. A failed baseline publishes no evidence directory and no image as a
passing result.

The output must not exist. Its parent and ancestor chain must be root-owned and
either non-writable by group/other or the standard sticky `/tmp`; this prevents
an unprivileged rename race while root publishes evidence. `/tmp` is the
recommended parent.

Nothing in the baseline reaches the network — not DigitalOcean, not Cloudflare,
not an Alpine mirror, not a container registry. Both builds and the whole signing
chain run under `unshare -n`, and the image module refuses to proceed if a route
survives. The repository gate is the one step that runs without a network
namespace; it starts no build and contacts nothing.

### Evidence contract

A successful directory uses contract `ajo.baseline.contract.v2` with manifest
schema `ajo.baseline.digitalocean.v4`, and contains exactly:

```text
manifest.tsv
metrics.tsv
budgets.tsv
equivalence.tsv
checksums.sha256
repository-check.log
build-a.log
build-b.log
verify-a.log
verify-b.log
qemu-img-a.log
qemu-img-b.log
qemu-img-compare.log
manifest-a.tsv
manifest-b.tsv
inputs.lock
release-roots
release-trust
release-trust.sig
release-high-water
release-a
release-a.sig
release-a.sha256
release-b
release-b.sig
release-b.sha256
commit.tsv
```

`test/baseline-contract.tsv` is the single definition of the allowed files,
manifest fields, metric order, units, enforcement policy, comparator, and
limit. `commit.tsv` is a three-line control file written after every checksummed
file; it binds the SHA-256 of `checksums.sha256`. The directory is not delivered
to the operator unless independent verification and private-session cleanup
both succeed.

Hard ceilings are:

| Metric | Limit |
| --- | ---: |
| Compressed artifact, both builds | 100 MiB |
| qcow2 file / allocated / virtual, both builds | 200 MiB / 200 MiB / 2 GiB |
| Root filesystem used | 192 MiB |
| Installed packages | 112 |

The package budget is at its ceiling: the closure is exactly 112 packages, so
adding one direct dependency without removing another fails the baseline.

Monitor-only thresholds are 45 seconds per build. Monitor failures remain
explicit rows and warnings; they do not turn the hard budget result into
failure.

The guest resource budgets — idle process RSS, OpenRC service counts, reserved
filesystem, installed bytes — are not enforced here, because the baseline boots
no guest to measure them. They are recorded as a deferred gate with an explicit
re-arming trigger rather than dropped.

These are local regression guardrails, not service-level objectives or proof of
live DigitalOcean compatibility.

### Independent verification

Verify an existing receipt without root and without changing it:

```sh
./test/test.sh baseline verify /tmp/ajo-baseline-evidence
```

The verifier is a separate read-only executable. It rejects missing, extra,
empty, non-regular, symlinked, tampered, misordered, malformed, or stale
evidence; recomputes the exact metric and budget contract; rejects every hard
budget failure; and accepts monitor failures only when the hard result remains
`pass`.

The evidence records what one local run observed, on one builder, by one
operator.

## Known release blockers

- The live evidence is thin: a handful of single-session canaries, one operator,
  each host deleted in the same session it was created. Nothing has run
  unattended, survived a day, or been reproduced on a second machine or by a
  second person.
- Every certificate this project has obtained came from Let's Encrypt staging,
  which no browser trusts. Production is the same mechanism against a different
  URL and has never been executed. A successful renewal has no proof either;
  only the no-op and the fail-closed path have been exercised.
- Recovery was drilled once, `[LIVE]` on 2026-07-26, through the provider's
  Recovery ISO: the rescue environment mounted the disk on its own, without
  being told anything about it, and root read the `0700`/`0600` paths the first
  boot wrote and found the private receipt intact. That drill
  had a healthy host and a network. Recovery of a degraded host, recovery with
  no network over the serial console alone, and repairing rather than reading
  are all unproven. The Recovery ISO is not in the provider API, so no test in a
  clone can exercise it; `test/build.test.sh` guards only the ordinary disk
  layout the path depends on.
- Signing runs only inside the test harness, with an ephemeral identity minted
  per run. No release has been signed with a durable identity, and `build.sh`
  does not invoke the signing chain.
- The frozen AWS, Azure and GCP profiles were removed on 2026-07-27 rather than
  repaired. They baked reusable SSH host keys into every image, permitted root
  login by key, and fetched and executed metadata user-data as root while
  swallowing its failure — the first and second of the rules this project holds
  itself to. Nothing tested them and only `build.sh` reached them. Recover them
  from `git log` if a second profile ever needs the reference; it will more
  likely be written against the sealed builder, which they predate.
- There is no backup, restore, host replacement, or rollback path, and no
  command in this repository provisions a host or uploads an image.

A successful local baseline proves the local build, reproducibility, cleanup,
and evidence contracts. A green smoke test proves what QEMU can show. Neither is
a live-provider acceptance test.

## Repository map

| Path | Responsibility |
| --- | --- |
| `build.sh` | Provenance, dispatch, and the sealed build's environment |
| `providers/digitalocean.sh` | Sealed, network-isolated DigitalOcean image build, the guest first boot it installs, and fail-closed root inspection |
| `release.sh` | Offline signing, hash-chained trust bundle, and anti-rollback high-water mark |
| `inputs.conf`, `inputs.lock`, `inputs.sh` | Reviewed Alpine inputs, exact lock, content-addressed sealing, materialization, and offline verification |
| `check.sh` | Read-only secret, shell, contract-test, safety-floor, and whitespace gate |
| `test/floor.tsv` | Executable safety-floor contract |
| `measure.sh` | Read-only builder/host metrics |
| `test/test.sh` | Thin local command adapter |
| `test/smoke.sh` | QEMU boot harness: eight boots per run against a metadata fixture |
| `test/baseline.sh` | Build twice, compare, sign, measure, clean up, and publish evidence |
| `test/baseline-contract.tsv` | Canonical evidence fields, metrics, and budgets |
| `test/baseline-verify.sh` | Independent read-only evidence verifier |
| `test/guest-metrics.sh` | Single in-guest idle metrics snapshot |
| `test/check.sh`, `test/*.test.sh` | Black-box contract suites run by `check.sh`, one per subject |
| `test/metadata/` | Local provider metadata fixtures |
| `packages/ajo-kit-server/` | The `kit deploy` plugin for ajo-kit Apps, and deploy v0 (`deploy.sh`): one App on one reachable host, over SSH |
| `packages/admin/` | The administration App for an `ajo-server` host, built with ajo-kit; runs as the first tenant |
| `canary/` | Delete recorded canary resources by ID, prove the account clean, add one DNS record |
| `measurement/node-placeholder/` | Placeholder OCI image used to measure what an App costs a host |

## Modernization boundary

The project keeps a small first-party first boot instead of adding
`cloud-init`, Python, YAML, or a general initialization framework. That decision
is closed, and it now has a working implementation behind it rather than an
intention.

That is still not a compatibility claim. Importing and booting a custom Alpine
image with a non-`cloud-init` first boot works; DigitalOcean *supporting* it is
a separate question, and the answer is not in their documentation.

Release still requires a durable signing identity, a backup and restore path,
host replacement and rollback, a certificate from a production authority, and
more than one live session to draw a line through.
