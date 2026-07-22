# ajo-server

`ajo-server` builds a compact Alpine Linux host image for Ajo applications. The repository is in a pre-release modernization, with DigitalOcean as the only active provider slice.

> [!CAUTION]
> The current image is not production-ready. It has unresolved host-key, first-boot, build-isolation, and verification defects. Use it only in a disposable local environment.

## Support status

| Area | Current repository state |
| --- | --- |
| DigitalOcean | Active modernization target. The legacy builder emits a BIOS `qcow2.bz2` artifact, but no release is supported yet. |
| AWS, Azure, GCP | Frozen legacy profiles. They remain as code archaeology, not supported deployment targets. |
| Alpine | The builder uses the `v3.22` repositories while build metadata and one `os-release` path declare `3.22.2`. The package set is not locked. |
| Provisioning | A custom OpenRC first-boot script is used; `cloud-init` is not installed. The implementation is being hardened before release. |
| Deployment | There is no supported production provision, replacement, rollback, or cleanup command yet. |

## Current image

The DigitalOcean profile currently builds an x86_64, BIOS-bootable Alpine image with a 2 GiB virtual ext4 disk and bzip2-compressed qcow2 output.

The guest includes:

- BusyBox, OpenRC, `linux-virt`, OpenSSH, doas, and filesystem tools;
- Podman, iptables, and nginx;
- an `ajo` user in `wheel`, currently with passwordless doas;
- OpenRC entries for SSH, nginx, Podman, and NTP;
- a custom metadata client and first-boot service;
- nginx listening on plain HTTP port 80.

It does not configure Cloudflare, public TLS, application routes, backups, or the Ajo control plane.

## Current build flow

```mermaid
flowchart LR
    cli[build.sh digitalocean] --> build[build.sh]
    build --> rootfs[make.sh]
    build --> common[providers/common.sh]
    build --> profile[providers/digitalocean.sh]
    metadata[metadata.sh] --> common
    rootfs --> artifact[DigitalOcean qcow2.bz2]
    common --> artifact
    profile --> artifact
    harness[test/test.sh] -. local QEMU checks .-> artifact
```

## Build environment

Run the builder from the repository root on a dedicated disposable Alpine Linux
host with root access, outbound access to Alpine repositories, QEMU/NBD support,
and the complete build toolchain already installed. Preinstall dependencies for
baseline runs so the measured builder does not add or remove host packages.

The current interface is:

```sh
doas ./build.sh digitalocean
```

The output name is `ajo-digitalocean-YYYY-MM-DD-HHMM.qcow2.bz2`. The command creates a local artifact; it does not upload an image or mutate DigitalOcean.

> [!WARNING]
> The legacy fallback in `build.sh` installs its whole dependency set when any required build command is missing, then removes that whole set. This can remove packages which already existed. Phase 2 therefore requires a fully provisioned disposable builder and does not rely on this fallback.

The script also accepts `aws`, `azure`, `gcp`, and `all`, but those profiles are frozen and are not part of the active support surface.

## Read-only host measurements

`measure.sh` captures a deterministic, versioned host snapshot without changing
the host or contacting a cloud provider:

```sh
./measure.sh host
./measure.sh host --format text
./measure.sh host --format json
./measure.sh --help
```

The measurement schema is `ajo.metrics.host.v2`. It includes capture epoch,
kernel release, the explicit presence and validated value of
`/etc/alpine-release`, integer uptime, logical CPU count, `MemTotal`,
`MemAvailable`, sampled/skipped process counts, approximate summed `VmRSS`, root
filesystem totals from `df -Pk`, installed APK package count, and OpenRC
runlevel-link count. A missing Alpine release file is recorded as `absent` with
an empty text value or JSON `null`; a present empty, malformed, unreadable, or
otherwise invalid file fails the complete snapshot. The command collects and
validates the complete snapshot before writing data to stdout. Invalid usage
exits `2`; collection or validation failure exits `1` with a generic error and
empty stdout.

The snapshot deliberately excludes hostname, addresses, process identity and
arguments, environment, memory maps, boot ID, cgroup paths, and secrets.
`MemAvailable` is a kernel estimate; summed `VmRSS` can count shared memory more
than once; OpenRC links do not prove that services are running; the APK count
measures neither installed bytes nor dependency cost; and `df` does not report
reserved blocks separately. These metrics are the input to a baseline, not a
resource budget or DigitalOcean compatibility claim by themselves.

## Provenanced current-image baseline

From a clean checkout in the dedicated Alpine builder, with all build and QEMU
dependencies already installed, capture the current DigitalOcean baseline with:

```sh
doas ./test/test.sh baseline digitalocean --output ../ajo-baseline-evidence
```

The command owns the build it measures, refuses a pre-existing build receipt or
DigitalOcean artifact, fixes QEMU at 512 MiB/1 vCPU without changing the normal
test defaults, and boots only a converted copy. It records the clean checkout's
commit and tree, materializes that commit in a private same-filesystem snapshot,
and runs the build, collectors, fixtures, and guest test inputs from that
snapshot. Git access to the original checkout uses an exact command-scoped
`safe.directory` exception with system and global Git configuration disabled;
the command does not mutate persistent Git configuration. The materialized tree
is checked against the recorded tree initially,
after the build and artifact checks, and immediately before a passing result is
finalized. The existing builder's `CI=true` `version-digitalocean` file is
validated as a regular one-line receipt, identified, read, and removed from the
private snapshot before only its two named image outputs are allowed as
untracked entries. Publication reserves a new
private output directory with create-only `mkdir`, populates it with verified
same-filesystem hard links, removes staging, and installs `commit.tsv` last. The
directory can therefore exist in an incomplete state during finalization. It
does not upload an image or contact DigitalOcean or Cloudflare. The workload
probe does contact the public container registry for an Alpine image pinned by
digest.

The artifact schema is `ajo.baseline.digitalocean.v2`. A complete `pass`
contains the source commit and clean-tree provenance; builder/tool versions;
configured QEMU memory/CPU plus guest-observed memory and CPU reconciliation;
monotonic build, SSH, observable-bootstrap, pull, and start durations; pristine
qcow2 virtual/allocated/file/compressed sizes and digests; an idle pre-workload
snapshot after a five-second quiescence interval for host and
filesystem/reserved-block metrics; the complete
installed APK set with bytes, direct dependencies, provided capabilities, and
world roots. `package-closures.tsv` resolves the installed graph with
`apk dot --installed` and records, for every package, the unique direct plus
indirect dependency count and installed bytes, excluding the package itself.
It also preserves the canonical resolved direct-package edges used for that
calculation, and final validation recomputes each closure and reconciles every
edge with the package requirements and provided capabilities. Primary and
provided versions are syntax-checked in one offline `apk version -c` batch;
`=`, `<`, `<=`, `>`, and `>=` edges are evaluated with quoted arguments through
`apk version -t`; negative constraints are checked against every installed
package and capability. Fuzzy (`~`, `<~`, `>~`) and identity-hash (`><`)
constraints fail closed because that comparison is not exposed by
`apk version -t`;
per-process RSS after at most three snapshot attempts, with every
enumerated PID retained as an auditable row, unavailable fields marked rather
than invented, strict `Kthread: 1` entries without `VmRSS` recorded explicitly
as kernel threads with zero userspace RSS, and a complete `pass` requiring zero
skipped rows;
collector/session ancestry is explicitly marked and excluded from the idle sum;
and OpenRC runlevel-link, unique enabled (resolvable), and started-service counts.
Every runlevel link remains auditable: a link that OpenRC cannot resolve is
recorded with `enabled=false` and `started=false` instead of being omitted or
inventing a status. It also contains pinned and guest-time-bounded Podman
pull/start evidence, conditional
time-bounded nginx timing reconciled with the service inventory, metadata and QEMU logs, and
verified SHA-256 checksums covering the final manifest (including `result`) and
every regular evidence file. Bootstrap duration means the first post-SSH observation of
`/var/lib/ajo/.bootstrapped`, not the exact internal completion instant.

`budgets.tsv` has schema `ajo.baseline.budgets.v1` and the versioned profile
`ajo.baseline.digitalocean.phase2.v1`. The profile is defined in code and has no
environment override that can relax it. Its hard regression ceilings are:

| Evidence metric | Hard ceiling |
| --- | ---: |
| Compressed source artifact | 100 MiB |
| qcow2 file / allocated / virtual size | 200 MiB / 200 MiB / 2 GiB |
| Root filesystem used / reserved | 192 MiB / 128 MiB |
| Installed package count / bytes | 112 / 176 MiB |
| Idle pre-workload process RSS sum | 72 MiB |
| OpenRC runlevel links / enabled services / started services | 16 / 14 / 12 |

The same report records monitor-only thresholds: build 45 seconds, first SSH
10 seconds, observable bootstrap 10 seconds, pinned Podman pull 30 seconds,
container start 1 second, and, when nginx is active, 500 milliseconds total,
5 milliseconds mean, and at least 200 requests per second for the bounded
100-request probe. An exceeded monitor emits a warning and remains visible as a
failed row without changing the overall budget result. Inactive nginx produces
three explicit `skipped` rows. Missing, duplicate, or malformed metric inputs
fail closed before a report is published, and final validation regenerates the
canonical report so profile, policy, value, or result tampering is rejected.

These values are local 512 MiB/1 vCPU regression guardrails, not DigitalOcean
service-level objectives or proof of live-provider behavior. Package and
service counts also do not replace package/service identity evidence or the
input-sealing work scheduled for Phase 4. Tightening a guardrail is a reviewed
profile change and requires a new profile version.

`build-resources-{before,after}.tsv` records only transient NBD connections,
mounts, and the type plus device/inode identity of the current builder's
`/tmp/make.*` and `/tmp/tmp.*` paths; the snapshots must match exactly. The
inspection is read-only and does not create, remove, or reinterpret persistent
builder state.

Consumers must treat an output as unpublished unless `commit.tsv` is a regular
file with schema `ajo.baseline.commit.v1`, the same `result` as the manifest,
and the SHA-256 of the published `checksums.sha256`; they must then verify the
indexed evidence checksums. A missing or invalid marker means incomplete. If
the publisher cannot record the reserved directory identity, it fails closed
and preserves that uncertain path for explicit inspection instead of deleting
it.

This is a repeatable measurement procedure with recorded provenance, not a
hermetic or bit-reproducible build. Alpine repositories and guest build inputs
remain mutable until the input-sealing work in Phase 4 is complete, so two runs
of the same commit can legitimately resolve different packages or image
digests; the evidence records what each run actually used.

An expected build or runtime failure still publishes a `fail` artifact with the
first failed stage and available logs, then exits nonzero. Unexpected evidence
or cleanup failures also exit nonzero. Owned processes, metadata networking,
receipts, the immutable source snapshot, and the test session are finalized
before a `pass` becomes visible;
the exit trap remains a retry safety net. A `pass` means that the evidence set is
complete and internally valid and every hard budget in the recorded profile
passed. Monitor failures remain visible and do not change that result. A pass
does not mean that a future run, release gate, or live DigitalOcean compatibility
will pass.
After source and artifact verification, the built `.qcow2` and `.qcow2.bz2` are
published create-only into the original checkout as verified hard links. They
remain explicit local build outputs even if a later metadata, QEMU, guest, or
workload gate makes the baseline artifact `fail`, matching the build-output
lifecycle rather than the evidence lifecycle. Their inode identities and
recorded SHA-256 content are checked again before baseline finalization; they
must still be cleaned by exact path when no longer needed.

`.github/workflows/digitalocean-baseline.yml` is the CI publication path. It is
manual-only, accepts only `master`, uses an Alpine 3.24.1 container pinned by
digest on an ephemeral GitHub-hosted runner, uploads pass or failure evidence
for 30 days, and has no DigitalOcean or Cloudflare credentials. It fails closed
when the hosted kernel lacks NBD rather than changing the build environment.
Committing the workflow is not evidence that this gate passed: the gate remains
unverified until an explicitly authorized dispatch uploads an artifact whose
internal checksums verify.

## Local test harness

Run the read-only repository gate from an Alpine environment with BusyBox ash,
ShellCheck, Git, and the `awk`, `cat`, `cmp`, `chmod`, `dirname`, `env`, `grep`,
`ln`, `mkdir`, `mktemp`, `rm`, and `sort` applets available:

```sh
./check.sh
```

It scans text and binary blobs independently in the index and current
publishable worktree, rejecting obvious credential content plus conventional
private-key and private-key-container filenames. Content matches and conventional
private-key filenames report only the affected path. If a path contains
credential-shaped material, the diagnostic reveals neither path nor match. It
then parses and lints every tracked or unignored local `*.sh` file and checks
both staged and unstaged diffs for whitespace errors. It also runs the host
logging contract when present, covering builder and harness streams plus
metadata-mock diagnostics. The command accepts no arguments, does not install
dependencies, and does not require root. Its self-contained integration tests
include `ash test/check.sh`, `ash test/logging.test.sh`,
`ash test/measure.test.sh`, `ash test/session.test.sh`,
`ash test/baseline.test.sh`,
`ash test/baseline-run.test.sh`, `ash test/baseline-ci.test.sh`,
`ash test/guest-baseline.test.sh`, and `ash test/readiness.test.sh`.

The repository contains a legacy metadata mock and QEMU harness:

```sh
./test/test.sh status
./test/test.sh check
doas ./test/test.sh test digitalocean
```

`test` creates one owned session: an Ed25519 identity, metadata process, optional
loopback alias, converted image, and QEMU child. It removes those exact resources
on success, failure, or interruption. `start digitalocean` is an optional
foreground metadata-only session that also cleans itself on exit.
QEMU SSH, HTTP, and container forwards bind only to IPv4 loopback, and the
harness probes them through the literal `127.0.0.1` address.

Only the generated public key is exported to the metadata fixtures; the private
key remains mode `0600` inside the session's mode `0700` directory. The mocks
still are not evidence of DigitalOcean compatibility, recovery, production
security, or operation within the target resource budget.

The harness never installs or removes host packages. Missing required
dependencies are errors and `check` exits non-zero; optional readiness state is
reported as `[ajo] [warning]` for explicit action in the dedicated builder.

Shell scripts are pinned to LF line endings so Windows checkouts remain
parseable by BusyBox ash. The static gate and a local 512 MiB/1 vCPU image-build
and QEMU boot baseline have a clean receipt. CI publication and live-provider
gates remain incomplete.

## Known release blockers

- SSH host keys are generated while building the image, so instances can inherit the same host identity.
- First boot ignores some critical failures and can still write its success marker.
- The DigitalOcean bootstrap executes metadata user-data as root; the target provisioner omits it and first boot has no fetch, parser, or executor for it.
- Dependency installation and cleanup can mutate the build host incorrectly.
- Version labels can diverge from the packages actually resolved from Alpine mirrors.
- The custom first-boot path is outside DigitalOcean's documented provisioning alternatives and needs an explicit live support gate.

DigitalOcean's current [custom-image requirements](https://docs.digitalocean.com/products/custom-images/how-to/upload/) remain the external provider boundary. A local boot does not prove that boundary.

## Repository map

| Path | Responsibility |
| --- | --- |
| `.github/workflows/digitalocean-baseline.yml` | Manual master-only CI baseline and evidence upload |
| `build.sh` | Legacy orchestration, dependency handling, and provider output conversion |
| `make.sh` | Disk layout, Alpine rootfs, bootloader, packages, and service enablement |
| `metadata.sh` | Shared metadata HTTP client installed into the guest |
| `providers/common.sh` | Shared guest configuration |
| `providers/digitalocean.sh` | Current DigitalOcean-specific first-boot setup |
| `providers/aws.sh` | Frozen AWS profile |
| `providers/azure.sh` | Frozen Azure profile |
| `providers/gcp.sh` | Frozen GCP profile |
| `check.sh` | Read-only secret, shell, and whitespace gate |
| `measure.sh` | Read-only, versioned text/JSON host measurement |
| `test/check.sh` | Isolated integration tests for the repository gate |
| `test/logging.test.sh` | Stream, severity, CLI-usage, and host-log contract |
| `test/measure.test.sh` | Host-measurement schema, validation, and fail-closed contract |
| `test/baseline.sh` | Atomic artifact ownership, budget evaluation, validation, and publication |
| `test/baseline-run.sh` | DigitalOcean build, 512 MiB QEMU, measurement, budgets, and evidence orchestration |
| `test/baseline.test.sh` | Artifact race, budget, schema, checksum, and cleanup contract |
| `test/baseline-run.test.sh` | Complete, hard/monitor-budget, and failing orchestration with isolated fakes |
| `test/baseline-ci.test.sh` | Manual trigger, immutable action, privilege, and artifact-upload workflow contract |
| `test/guest-baseline.sh` | Read-only guest filesystem, APK, process, and OpenRC inventory |
| `test/guest-baseline.test.sh` | Guest collector schemas, validation, and cleanup contract |
| `test/readiness.sh` | Bounded HTTP readiness used before nginx verification and timing |
| `test/readiness.test.sh` | HTTP success, timeout, arity, and retry-budget contract |
| `test/session.sh` | Ephemeral SSH identity and exact session-directory ownership |
| `test/session.test.sh` | Identity, permissions, uniqueness, and cleanup tests |
| `test/metadata/ssh-key.php` | Shared fail-closed metadata public-key validator |
| `test/test.sh` | Legacy metadata, QEMU, SSH, HTTP, and cleanup harness |

## Modernization boundary

The project keeps a small first-party first boot instead of adopting `cloud-init`, Python, YAML, or a general initialization framework.

That decision is not a compatibility claim. Release requires a fail-closed implementation, unique host identity, hermetic inputs, measured resource budgets, recovery evidence, and an opt-in live DigitalOcean canary.

Until those gates pass, the code describes a legacy image builder under repair, not a deployable Ajo platform.
