# Architecture

ajo-server has two build products: a HostImage and independently deployed App
artifacts. The HostImage supplies the operating system and host tools; App
artifacts run under ajo-engine in rootless containers.

## Repository map

| Location | Owns |
| --- | --- |
| [src/build.sh](../src/build.sh) | Build entry, source provenance and environment |
| [src/image.sh](../src/image.sh) | Private namespace dispatcher |
| [src/inputs.sh](../src/inputs.sh) | Signed inputs, package lock, cache verification and root materialization |
| [src/providers/digitalocean.sh](../src/providers/digitalocean.sh) | Image assembly, guest installation and root inspection |
| [src/guest](../src/guest) | Installed host programs and configuration |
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

The explicit [source inventory](../src/providers/digitalocean.sources) includes
itself, the dispatcher, builder, input modules and guest files. [source.sh](../src/source.sh)
validates canonical paths and computes an ordered path/digest inventory. The
builder binds its aggregate digest into the build identity and manifest, copies
only declared files and verifies the copy against the declared Git commit.
Guest programs are installed from that private snapshot, not a live checkout.
Transient file identities are checked during inventory and before/after copying
to reject replacement; they are excluded from the deterministic build digest.
Entrypoints reject symlinked bootstrap modules before sourcing any of them.

### Build-tool modules

The command scripts own argument handling and workflow. Their private modules
share the command's validated context; sourcing them does not start an operation.

| Module | Responsibility |
| --- | --- |
| [inputs/common.sh](../src/inputs/common.sh) | Input context, configuration checks, diagnostics and lifecycle |
| [inputs/format.sh](../src/inputs/format.sh) | Canonical lock parsing and serialization |
| [inputs/cache.sh](../src/inputs/cache.sh) | Verified blobs, signatures and base extraction |
| [inputs/root.sh](../src/inputs/root.sh) | Offline package materialization and installed-state verification |
| [inputs/lock.sh](../src/inputs/lock.sh) | Networked resolution and lock publication |
| [release/files.sh](../src/release/files.sh) | Stable snapshots, path policy and create-only publication |
| [release/trust.sh](../src/release/trust.sh) | Trust grammar, generations, key transitions and history |
| [release/envelope.sh](../src/release/envelope.sh) | Release envelopes, artifact binding and signature operations |

### Guest programs

Files in src/guest use the installed command name plus .sh. OpenRC services
use the -service.sh suffix; resource-limits.conf owns the resource policy.
The provider owns installation paths, modes, ownership and scheduling.

Start with [first-boot.sh](../src/guest/first-boot.sh) for host identity, metadata
and storage growth; [app-boundary.sh](../src/guest/app-boundary.sh) for containment;
and [ops-agent.sh](../src/guest/ops-agent.sh) for typed operations. Launch, TLS,
security, backup and projection programs are adjacent files.
The boot hostname and public-state codecs live in [boot-record.sh](../src/guest/boot-record.sh),
which the boot program and its contract tests both source directly.

The apps/data/images publishers share [projection.sh](../src/guest/projection.sh).
Its publish function takes a destination and complete record, preserves the old
record on failure and removes only its own temporary. Callers retain their
single-writer locks and collection-specific schemas.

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

The admin upload receiver owns SQLite reservations and immutable chunks under
its existing data root. A request authenticates an App-scoped bearer, reserves
the complete size, writes bounded chunks, then verifies the ordered SHA-256
before marking the upload ready. Recovery and deletion retain ownership
metadata until files are reconciled. This receiver does not submit a host
operation or import an OCI image; that deployment boundary remains separate.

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
successful restore. The [roadmap](roadmap.md#backup-completion) records the
remaining end-to-end recovery and operational acceptance work.

See [Security](security.md) for the privilege model and
[Operations](operations.md) for actual operator commands.
