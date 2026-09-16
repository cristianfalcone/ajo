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

The deployment supervisor imports an archive transferred over SSH or normalized
from a verified upload, gives the version a stable tag and launches it through
app-launch. The launcher owns mounts, environment, ports and resource containment.
Replacement records the previous image before stopping it and attempts to restore
that version if the new App does not answer. A failed rollback is recorded and
may require operator intervention.

The admin is normally the first deployment and receives the host-name port.
Other Apps and environments use the port registry. The same registry drives
launch, routing and health checks.

## State and operations

Host tools publish versioned TSV projections under /var/lib/ajo-state.
Apps consume read-only mounts of those projections; they do not receive a
Podman socket or arbitrary host command execution.

The admin's optional operations mount carries a FIFO. Lifecycle requests use a
closed set of verbs: start, stop, restart, remove, activate and update, with a
shared result carrying the request ID. Typed upload deployment uses the separate
ajo.deploy.request/v1 schema and private per-ID receipts. HTTP acceptance only
means the request was submitted; the caller must observe its eventual outcome.

Most host operations run as ajo-ops. Narrow root helpers establish resource
limits, maintain system configuration or apply security fixes. Rootless does
not make the admin unprivileged: its platform mounts and operations capability
are broader than a normal tenant's.

## Custom domain ownership

[app-domain.sh](../src/guest/app-domain.sh) owns up to eight exact custom domains
per production App, in addition to its generated `https://<app>.<host>` address.
The private root registry is `/var/lib/ajo-domains/state.json`; it admits at most
152 globally unique registrations. A one-hour TXT challenge under `_ajo.<domain>`
establishes ownership before routing or issuance. The complete first TXT string
must contain `ajo-domain=<challenge>`; splitting the proof across strings is not
supported. DNS owner comparison ignores case; proof comparison is exact. The
entire host/generated namespace, previews and platform workloads are reserved.

Every address retains its URL. The launcher preserves an operator-configured
`APP_URL`, using the generated address only when no value is configured. It
mounts the App's root-owned origin directory read-only at `/ajo/origin` and sets
`AJO_ORIGINS_FILE=/ajo/origin/origins.json`. The bounded `ajo.origins/v1` manifest
contains the generated address and verified aliases, including the canonical
`APP_URL`. The deployment plugin declares this runtime capability; ordinary kit
Apps without that plugin do not acquire a filesystem dependency on it.

The runtime admits the direct Host against this manifest before serving routes
or assets. Browser writes must match the current address, so admitting two aliases
does not allow cross-alias CSRF. Forwarded headers do not expand the allowlist.
The canonical helper remains based on `APP_URL`; cookies and passkey relying-party
scope are not broadened by adding a domain.

Domain writes hold the deployment lock before the ingress lock. A fixed undo
record retains the registry, that domain's HTTP block, origin manifest, shared
TLS/ACME configuration and certificate/key until validation, reload and durable
commit finish. Each custom HTTP block is named by the domain digest. Boot and subsequent
mutations reconcile interrupted work. Verified ownership survives App replacement;
renewal uses the persistent port registry, so an absent container does not withdraw
TLS. Public active state also checks the running origin configuration, routing
and material. Activation probes the exact alias through ingress for the runtime's
`X-Ajo-Origins: v1` acknowledgement. When any verified alias exists, deployment
checks that capability through the generated host before accepting the candidate;
failure follows the existing deployment rollback. Start, restart and stored-version
activation also wait for this check. An incompatible start or restart is stopped;
failed activation attempts to restore the previous immutable image and checks it
again. The acknowledgement identifies runtime support, not cryptographic
attestation or continuous monitoring. Changes made outside the supported host
flows can leave recorded state stale.

The separate `ajo.domain.request/v1` FIFO schema accepts add, check and remove.
Per-ID results and pending TXT challenges cross only the read-only `--ops` mount
at `/ajo/ops/domains`. The shared `ajo.domains.state/v1` projection maps App to
domain and active/detail without challenges. Removal retains sibling aliases and
refuses the persisted or running canonical origin even when the App is stopped.
No domain operation edits environment values, creates provider DNS records or
adds an automatic www alias.

The [Domains tab](../packages/admin/README.md#production-domains) is within each
App's settings beside Secrets. It requires a browser session and global
`config:manage`, with CSRF protection and explicit rejection of Bearer credentials
even beside a cookie. Reads, writes and private receipt lookup bind the exact
route App. App-scoped certificate rows and incidents admit a custom name only
through an active exact association. A domain link requires both active host
state and its exact successful certificate row.

Domains and App Secrets share the host operations boundary: session-authorized
admin actions submit immutable requests; host-owned state and correlated receipts
are the source of truth; public projections contain only names and status. Values
and TXT challenges stay out of public state. Domains bind one exact App, origin,
route and certificate. Secrets replace the App environment without exposing
values. The [roadmap](roadmap.md) owns acceptance status and remaining deployment
coverage.

## App runtime and code ownership

The admin uses Ajo TSX, ajo-kit loaders/actions, SQLite and Kysely. Route
handlers read durable server state; SSE updates render that state. Browser
components do not implement a second host inventory or control plane.

admin-host resolves to runtime:app, runtime:fs and runtime:ipc in engine builds,
and to a Node adapter for development/tests. Its separate package supports
conditional exports; it is bundled into the admin, not deployed separately.

The admin virtual host streams `/api/uploads` request bodies through nginx with
a 512 KiB body limit. HTTP and TLS share the same location fragment; ordinary
App virtual hosts keep their own ingress policy.

The admin upload receiver owns SQLite reservations and immutable chunks under
its existing data root. A request authenticates an App-scoped bearer, reserves
the complete size, writes bounded chunks, then verifies the ordered SHA-256
before marking the upload ready. Recovery and deletion retain ownership
metadata until files are reconciled. Ready means stored bytes. A separate deploy
endpoint records the immutable intent and sends a typed FIFO request; it never
receives a Podman socket. Pending intents pin their source until a validated
private host receipt establishes a terminal result.

The operator-owned app-deploy supervisor shares one replacement path with SSH:
a private durable journal, global mutation lock, versioning, HTTP readiness and
immutable-image rollback. app-import copies the mapped admin chunks into a
project-quota workspace, verifies their digest and normalizes a single OCI image
in a separate Podman store. Both normalization and shared-store loading cross a
root-owned import cgroup before parsing; the supervisor drains descendants before
continuing. Private receipts are mounted only for operations-capable Apps and
never enter the ordinary shared state projection. This preserves the existing
trusted-owner model; it does not establish hostile multitenancy.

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


## App secret replacement

The App Secrets route requires an Owner browser session with global
`config:manage` and CSRF protection. It explicitly refuses Bearer credentials,
including a Bearer header beside a valid session cookie. `APP_URL` remains part
of the Domains and deployment workflow.

A submission replaces the complete desired App environment. The admin creates
one exclusive mode-0600 canonical request under
`/ajo/ops/config/requests`; names omitted from that request are removed. The
operations FIFO carries only the schema, attempt ID and target. Host-owned
journals apply or recover the replacement and publish a correlated terminal
result. Read-only views and selected receipts contain names, revision and status,
never values or digests. Route SSE tracks `app-config:<target>`.
