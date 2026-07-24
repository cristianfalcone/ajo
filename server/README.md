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
| DigitalOcean | Active local build and QEMU baseline. No supported release or deployment yet. |
| AWS, Azure, GCP | Frozen legacy profiles, not supported targets. |
| Alpine | 3.24.1 inputs are locked and independently verifiable; the legacy image build does not consume them yet. |
| First boot | Custom OpenRC bootstrap; `cloud-init` is not installed. |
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
- runs the CLI, sealed-input boundary, host-measurement, guest-measurement,
  baseline-verifier, and baseline-runner black-box suites;
- checks staged and unstaged diffs for whitespace errors.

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
3. verify that the build leaves NBD, mount, and temporary-resource state
   unchanged;
4. inspect the matching qcow2 and compressed artifact;
5. boot the private qcow2 with QEMU `q35`, KVM, 512 MiB, and one vCPU;
6. use an ephemeral Ed25519 client key, private known-hosts file, and owned
   local metadata fixture;
7. observe SSH and the current legacy `/var/lib/ajo/.bootstrapped` marker;
8. collect one idle guest snapshot, run a digest-pinned Podman workload, and
   probe nginx;
9. stop the exact QEMU and metadata PIDs, remove only the owned metadata
   address, and reconcile cleanup;
10. evaluate budgets, write `commit.tsv` last in the root-owned output, verify
    it, remove the private build session, and then transfer the complete
    directory to the non-root operator.

The first-boot result means only that the current legacy marker was observed
after SSH became reachable. It is not proof of the future fail-closed Receipt
contract.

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

A successful directory uses manifest schema
`ajo.baseline.digitalocean.v3`, budget profile
`ajo.baseline.digitalocean.phase2.v1`, and contains exactly:

```text
manifest.tsv
metrics.tsv
budgets.tsv
checksums.sha256
repository-check.log
build.log
qemu.log
builder-metrics.txt
guest-metrics.tsv
workload.tsv
apk-installed.txt
processes.txt
services.txt
world.txt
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
| Compressed artifact | 100 MiB |
| qcow2 file / allocated / virtual | 200 MiB / 200 MiB / 2 GiB |
| Root filesystem used / reserved | 192 MiB / 128 MiB |
| Installed packages / bytes | 112 / 176 MiB |
| Idle process RSS sum | 72 MiB |
| OpenRC links / enabled / started | 16 / 16 / 14 |

Monitor-only thresholds are build 45 seconds, SSH 10 seconds, observable
bootstrap 10 seconds, Podman pull 30 seconds, container start 1 second, nginx
500 milliseconds total, 5 milliseconds mean, and at least 200 requests per
second. Monitor failures remain explicit rows and warnings; they do not turn
the hard budget result into failure.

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

- SSH host keys are generated during image construction and can be cloned.
- Legacy first boot can ignore critical failures and still write its marker.
- Legacy DigitalOcean bootstrap fetches and executes metadata user-data as
  root.
- Builder dependency handling can mutate its host incorrectly.
- The legacy image build does not yet consume `inputs.lock` and its cache
  without network access.
- The custom first-boot path still needs an explicitly authorized live
  compatibility and recovery gate.

A successful local baseline proves only the local build, boot, measurement,
cleanup, and evidence contracts.

## Repository map

| Path | Responsibility |
| --- | --- |
| `build.sh` | Legacy orchestration and provider output conversion |
| `inputs.conf`, `inputs.lock`, `inputs.sh` | Reviewed Alpine inputs, exact lock, content-addressed sealing, and offline verification |
| `make.sh` | Disk, filesystem, Alpine rootfs, and bootloader construction |
| `metadata.sh` | Shared legacy metadata primitives installed in the guest |
| `providers/common.sh` | Current common guest configuration |
| `providers/digitalocean.sh` | Current DigitalOcean-specific bootstrap |
| `check.sh` | Read-only secret, shell, contract-test, and whitespace gate |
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
