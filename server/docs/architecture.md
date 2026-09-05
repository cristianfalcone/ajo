# Architecture

ajo-server has two build products: a HostImage and independently deployed App
artifacts. The HostImage supplies the operating system and host tools; App
artifacts run under ajo-engine in rootless containers.

## Repository map

| Location | Owns |
| --- | --- |
| [src/build.sh](../src/build.sh) | Build entry, source provenance and environment |
| [src/inputs.sh](../src/inputs.sh) | Signed inputs, package lock, cache verification and root materialization |
| [src/providers/digitalocean.sh](../src/providers/digitalocean.sh) | Image assembly, installed guest tools and root inspection |
| [src/release.sh](../src/release.sh) | Release signing and trust-chain verification |
| [src/measure.sh](../src/measure.sh) | Read-only host measurements |
| [packages/admin](../packages/admin/README.md) | Administration App |
| [packages/admin-host](../packages/admin-host/README.md) | Admin host capability adapter |
| [packages/ajo-kit-server](../packages/ajo-kit-server/README.md) | App deployment |
| [packages/backup](../packages/backup/README.md) | Encrypted backup workload |
| [.oci](../.oci) | Engine base and App container build contexts |
| [canary](../canary) | Receipt-based cleanup and verification for live test sessions |
| [tests](../tests) | Shell contracts and the image boot harness |

## HostImage build

The reviewed base and trust roots are in [inputs.conf](../src/inputs.conf).
[The profile](../src/providers/digitalocean.conf) selects direct packages.
[inputs.lock](../src/inputs.lock) records the signed base, indexes, exact package
closure and toolchain. Package counts and versions should be read from that
lock or a built manifest, not copied into prose.

The build verifies its cache, takes a private source snapshot, assembles the
root in isolated mount/network namespaces, inspects it and publishes a release
directory. Its identity includes source, input and builder identities.

The provider remains self-contained because the snapshot explicitly authenticates
its source inputs. Splitting installed guest programs into external files must
also extend source authentication, snapshotting and contract tests. A file move
alone would weaken that guarantee.

### Finding guest tools in the provider

Search by function or installed executable rather than reading the file in order:

| Concern | Search anchors |
| --- | --- |
| Build isolation and source capture | identify_builder_environment, copy_source_snapshot |
| Rootless runtime | configure_rootless_runtime |
| App launch and resource limits | app-launch, app-resume, app-boundary |
| State and operations | apps-projection, ops-agent |
| Network names and TLS | port-claim, app-vhost, renew-cert |
| Security updates | security-check, security-update |
| Local backup and recovery | backup-apps, app-restore |
| Backup coordinator setup | backup-connect, backup-kit |
| Boot and final verification | ajo-first-boot, inspect_root |

## Boot and deployment

First boot obtains the host name and owner SSH key from a fixed set of provider
metadata leaves. It creates host identity, grows the filesystem, configures
ingress and publishes its result. Identity persists across reboots; access
stays closed when a required boot step fails.

An App deployment loads an OCI archive over SSH, gives the version a stable
tag and launches it through app-launch. The launcher owns mounts, environment,
ports and resource containment. Replacement records the previous image before
stopping it and restores that version if the new App does not answer.

The admin is normally the first deployment and receives the host-name port.
Other Apps and environments use the port registry. The same registry drives
launch, routing and health checks.

## State and operations

Host tools publish versioned TSV projections under /var/lib/ajo-state.
Apps consume read-only mounts of those projections; they do not receive a
Podman socket or arbitrary host command execution.

The admin's optional operations mount carries a FIFO. Requests use a closed
set of verbs: start, stop, restart, remove, activate and update. The host
publishes a separate result with the request id. HTTP acceptance only means
the request was submitted; the UI must correlate the eventual result.

Most host operations run as ajo-ops. Narrow root helpers establish resource
limits, maintain system configuration or apply security fixes. Rootless does
not make the admin unprivileged: its platform mounts and operations capability
are broader than a normal tenant's.

## App runtime and code ownership

The admin uses Ajo TSX, ajo-kit loaders/actions, SQLite and Kysely. Route
handlers read durable server state; SSE updates render that state. Browser
components do not implement a second host inventory or control plane.

admin-host resolves to runtime:app, runtime:fs and runtime:ipc in engine builds,
and to a Node adapter for development/tests. Its separate package supports
conditional exports; it is bundled into the admin, not deployed separately.

Backup is a separate workload. It needs access to all App databases and a
private signing/spool directory. Keeping those capabilities outside the HTTP
admin also lets capture continue when the admin is redeployed.

## Backup layers

| Layer | Purpose | Evidence it provides |
| --- | --- | --- |
| Admin backup artifact | Export and verify the accounts database | Integrity/hash and table counts on the copy |
| Host backup-apps/app-restore | Local App-data recovery | Verified local archives and restore path |
| Backup coordinator | SQLite snapshots/deltas, encryption and remote upload | Remote readback of immutable units |

A local archive is not off-host protection. Remote readback is not proof of a
successful restore. The backup package documents the remaining live recovery
and long-duration validation work.

See [Security](security.md) for the privilege model and
[Operations](operations.md) for actual operator commands.
