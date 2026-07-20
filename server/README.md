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

Run the builder from the repository root on an Alpine Linux host with root access, outbound access to Alpine repositories, QEMU/NBD support, and the required block-device tools.

The current interface is:

```sh
doas ./build.sh digitalocean
```

The output name is `ajo-digitalocean-YYYY-MM-DD-HHMM.qcow2.bz2`. The command creates a local artifact; it does not upload an image or mutate DigitalOcean.

> [!WARNING]
> `build.sh` installs its dependency set when any command is missing, then removes the whole set. That can remove packages which already existed. Use a disposable builder.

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

The measurement schema is `ajo.metrics.host.v1`. It includes capture epoch,
kernel and Alpine releases, integer uptime, logical CPU count, `MemTotal`,
`MemAvailable`, sampled/skipped process counts, approximate summed `VmRSS`, root
filesystem totals from `df -Pk`, installed APK package count, and OpenRC
runlevel-link count. The command collects and validates the complete snapshot
before writing data to stdout. Invalid usage exits `2`; collection or validation
failure exits `1` with a generic error and empty stdout.

The snapshot deliberately excludes hostname, addresses, process identity and
arguments, environment, memory maps, boot ID, cgroup paths, and secrets.
`MemAvailable` is a kernel estimate; summed `VmRSS` can count shared memory more
than once; OpenRC links do not prove that services are running; the APK count
measures neither installed bytes nor dependency cost; and `df` does not report
reserved blocks separately. These metrics are the input to a baseline, not a
resource budget or DigitalOcean compatibility claim by themselves.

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
are `ash test/check.sh`, `ash test/logging.test.sh`, and
`ash test/measure.test.sh`.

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

Only the generated public key is exported to the metadata fixtures; the private
key remains mode `0600` inside the session's mode `0700` directory. The mocks
still are not evidence of DigitalOcean compatibility, recovery, production
security, or operation within the target resource budget.

The harness never installs or removes host packages. Missing required
dependencies are errors and `check` exits non-zero; optional readiness state is
reported as `[ajo] [warning]` for explicit action in the dedicated builder.

Shell scripts are pinned to LF line endings so Windows checkouts remain
parseable by BusyBox ash. The static gate is available; image-build, boot, and
live-provider gates remain incomplete.

## Known release blockers

- SSH host keys are generated while building the image, so instances can inherit the same host identity.
- First boot ignores some critical failures and can still write its success marker.
- The DigitalOcean bootstrap executes metadata user-data as root; the target provisioner omits it and first boot has no fetch, parser, or executor for it.
- Dependency installation and cleanup can mutate the build host incorrectly.
- Version labels can diverge from the packages actually resolved from Alpine mirrors.
- The owned-session QEMU path still needs a clean end-to-end boot receipt.
- The custom first-boot path is outside DigitalOcean's documented provisioning alternatives and needs an explicit live support gate.

DigitalOcean's current [custom-image requirements](https://docs.digitalocean.com/products/custom-images/how-to/upload/) remain the external provider boundary. A local boot does not prove that boundary.

## Repository map

| Path | Responsibility |
| --- | --- |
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
| `test/session.sh` | Ephemeral SSH identity and exact session-directory ownership |
| `test/session.test.sh` | Identity, permissions, uniqueness, and cleanup tests |
| `test/metadata/ssh-key.php` | Shared fail-closed metadata public-key validator |
| `test/test.sh` | Legacy metadata, QEMU, SSH, HTTP, and cleanup harness |

## Modernization boundary

The project keeps a small first-party first boot instead of adopting `cloud-init`, Python, YAML, or a general initialization framework.

That decision is not a compatibility claim. Release requires a fail-closed implementation, unique host identity, hermetic inputs, measured resource budgets, recovery evidence, and an opt-in live DigitalOcean canary.

Until those gates pass, the code describes a legacy image builder under repair, not a deployable Ajo platform.
