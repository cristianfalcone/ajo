# ajo-server

`ajo-server` builds a compact Alpine Linux host image for Ajo Apps.
DigitalOcean is the only active modernization slice; the repository is still
pre-release.

> [!CAUTION]
> The current image is not production-ready. Host identity, first boot, build
> isolation, sealed-input build integration, recovery, and live-provider
> acceptance still have unresolved defects.

## Support status

| Area | Current state |
| --- | --- |
| DigitalOcean | Active sealed local build. No supported release or deployment yet. |
| AWS, Azure, GCP | Frozen legacy profiles, not supported targets. |
| Alpine | 3.24.1 inputs are locked, independently verifiable, and consumed by the DigitalOcean build without network access. |
| Booting | **Nothing in this repository boots an image.** The build proves hermetic assembly, not that the artifact works. |
| First boot | Not implemented in the sealed image. The legacy OpenRC bootstrap remains only in the frozen profiles. `cloud-init` is not installed. |
| Cloud operations | No provision, replacement, DNS, rollback, or cleanup command is supported yet. |

## Current image

The DigitalOcean profile builds an x86_64 BIOS-bootable qcow2 with a 2 GiB
virtual ext4 disk and a bzip2-compressed upload artifact. The guest includes
BusyBox, OpenRC, `linux-virt`, OpenSSH, doas, Podman, iptables, and nginx.

The image does not configure Cloudflare, public TLS, application routes,
backups, or the Ajo control plane.

```mermaid
flowchart LR
    cli["build.sh digitalocean"] --> build["build.sh"]
    build --> disk["make.sh"]
    build --> common["providers/common.sh"]
    build --> profile["providers/digitalocean.sh"]
    metadata["metadata.sh"] --> common
    disk --> qcow2["qcow2 + qcow2.bz2"]
    common --> qcow2
    profile --> qcow2
```

## Sealed Alpine inputs

`inputs.conf` is the single reviewed source for Alpine 3.24.1, its trust roots,
and the direct DigitalOcean package set. `inputs.lock` records the exact base
artifact, signed indexes, complete package closure, hashes, repositories, and
apk-tools v3 toolchain.

From the dedicated disposable Alpine builder, create or refresh the lock with
network access:

```sh
doas mkdir -p /var/cache/ajo-inputs
doas ./inputs.sh lock digitalocean --cache /var/cache/ajo-inputs
```

The cache path must be absolute, canonical, different from `/`, owned by the
invoking root user, and not writable by group or world. The command accepts only HTTPS provenance,
verifies the reviewed release and APK trust roots, signatures and checksums,
publishes each blob create-only under its SHA-256 identity, materializes the
complete package set with scripts and triggers, and publishes the lock last.
Changing the lock is a reviewed supply-chain update.

Verify the committed lock entirely from that cache:

```sh
doas unshare -n ./inputs.sh verify --cache /var/cache/ajo-inputs
```

The network namespace is an external proof that no mirror is consulted.
`verify` also asks apk-tools to disable network access, reconstructs a clean
root, executes package scripts and triggers, and checks Alpine identity,
toolchain, and the exact installed inventory. This verifies inputs; wiring the
legacy image build to consume only this cache belongs to the next build phase.

## Build

Use a dedicated disposable Alpine host with root access, KVM, NBD, outbound
access to Alpine repositories, and all dependencies already installed:

```sh
doas ./build.sh digitalocean
```

The command creates
`ajo-digitalocean-YYYY-MM-DD-HHMM.qcow2.bz2` and its matching qcow2 in the
current directory. It does not upload an image or contact DigitalOcean or
Cloudflare.

> [!WARNING]
> The legacy dependency fallback in `build.sh` can remove packages that existed
> before the build. Preinstall the complete toolchain; the authoritative
> baseline aborts before invoking this fallback when a dependency is missing.

The builder still accepts the frozen `aws`, `azure`, `gcp`, and `all` targets.
They are not part of the active support surface.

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
- runs the CLI, sealed-input boundary, build, release-signing,
  host-measurement, guest-measurement, baseline-verifier, and baseline-runner
  black-box suites;
- verifies the safety-floor contract in `test/floor.tsv`: every armed row must
  name evidence that exists, and every pending or deferred row must name a
  trigger;
- checks staged and unstaged diffs for whitespace errors.

It enumerates with `git ls-files --cached --others`, so untracked work is
covered without committing first.

It accepts no arguments and never installs dependencies.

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
> hermetically and reproducibly. It says nothing about whether the artifact gets
> a DHCP lease, accepts SSH, or grows its filesystem — none of which any test in
> this repository currently checks.

The build artifact and qcow2 remain inside the private session and are removed
after measurement. Use `build.sh` directly when a local image output is
required. A failed baseline publishes no evidence directory and no image as a
passing result.

The output must not exist. Its parent and ancestor chain must be root-owned and
either non-writable by group/other or the standard sticky `/tmp`; this prevents
an unprivileged rename race while root publishes evidence. `/tmp` is the
recommended parent.

The command does not access DigitalOcean or Cloudflare. The build contacts
configured Alpine repositories, and the workload probe contacts the public
container registry for this pinned image:

```text
docker.io/library/alpine@sha256:e0baf8c394150ac5a14925e179100519f5e37c53547f647acbd9f8eb3e5c4528
```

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

Monitor-only thresholds are 45 seconds per build. Monitor failures remain
explicit rows and warnings; they do not turn the hard budget result into
failure.

The guest resource budgets — idle process RSS, OpenRC service counts, reserved
filesystem, installed bytes — are not enforced here, because nothing boots a
guest to measure them. They are recorded as a deferred gate with an explicit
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

The evidence records what one local run observed. The baseline still invokes
the legacy build path, which is not wired to the sealed cache yet; that
integration belongs to the next build phase.

## Known release blockers

- **No image produced by the current build has been imported or booted on real
  hardware**, and no test in this repository boots one. Bootability, DHCP,
  filesystem growth, and SSH reachability are unproven by code.
- The sealed image has no first boot, no network configuration, no user, and no
  host keys. Its manifest reports `host_contract_ready false`, which is accurate
  and deliberate.
- Recovery on a real Droplet is untested. A key-only image with no `cloud-init`
  and no baked password has exactly one out-of-band path back, and the Droplet
  console depends on an agent this profile disables.
- The frozen AWS and Azure profiles still bake reusable SSH host keys, permit
  root login, and fetch and execute metadata user-data as root. They are not
  supported targets, but the code remains in the tree.
- Signing runs only inside the test harness, with an ephemeral identity minted
  per run. No release has been signed with a durable identity, and `build.sh`
  does not invoke the signing chain.

A successful local baseline proves only the local build, reproducibility,
cleanup, and evidence contracts.

## Repository map

| Path | Responsibility |
| --- | --- |
| `build.sh` | Orchestration, provider selection, and output conversion |
| `digitalocean-image.sh` | Sealed, network-isolated DigitalOcean image build and fail-closed root inspection |
| `hostimage-release.sh` | Offline signing, hash-chained trust bundle, and anti-rollback high-water mark |
| `inputs.conf`, `inputs.lock`, `inputs.sh` | Reviewed Alpine inputs, exact lock, content-addressed sealing, and offline verification |
| `make.sh` | Legacy disk, filesystem, Alpine rootfs, and bootloader construction |
| `metadata.sh` | Legacy metadata primitives installed in the guest |
| `providers/common.sh` | Legacy common guest configuration |
| `providers/digitalocean.sh` | Legacy DigitalOcean-specific bootstrap |
| `check.sh` | Read-only secret, shell, contract-test, safety-floor, and whitespace gate |
| `test/floor.tsv` | Executable safety-floor contract |
| `measure.sh` | Read-only builder/host metrics |
| `test/test.sh` | Thin local command adapter |
| `test/baseline.sh` | Build, boot, measurement, cleanup, and publication |
| `test/baseline-contract.tsv` | Canonical evidence fields, metrics, and budgets |
| `test/baseline-verify.sh` | Independent read-only evidence verifier |
| `test/guest-metrics.sh` | Single in-guest idle metrics snapshot |
| `test/metadata/` | Local provider metadata fixtures |

## Modernization boundary

The project keeps a small first-party first boot instead of adding
`cloud-init`, Python, YAML, or a general initialization framework.

That is not a compatibility claim. Release still requires unique host identity,
fail-closed first boot, a lock-bound hermetic image build, recovery evidence,
and a separately authorized live DigitalOcean canary.
