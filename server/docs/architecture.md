# Architecture

ajo-server has two build products: a HostImage and independently deployed App
artifacts. The HostImage supplies the operating system and host tools; App
artifacts run under ajo-engine in rootless containers.

## Repository map

| Location | Owns |
| --- | --- |
| [src/build.sh](../src/build.sh) | Build entry and source commit |
| [src/image.sh](../src/image.sh) | Private build phases and namespaces |
| [src/lib.sh](../src/lib.sh) | Shared build helpers: messages, hashes, builder tools, APK inventory |
| [src/inputs.sh](../src/inputs.sh) | Signed inputs, package lock, cache verification and root materialization |
| [src/providers/digitalocean.sh](../src/providers/digitalocean.sh) | Image assembly, install tables and root inspection |
| [src/guest](../src/guest) | Installed host programs and configuration |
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

build.sh loads nothing from the checkout. It refuses a dirty checkout, resolves
HEAD once to a commit and writes that commit's src blobs, as stored and without
attributes or filters, into a private workspace, refusing any entry that is not
a regular file. Everything else runs from that copy: image.sh checks the
builder, enters private mount and network namespaces, hashes the builder
packages and tools, verifies the input cache, assembles the root, inspects it
and publishes a release directory. The build identity binds the commit, its
tree and the builder identity.

The guest is installed from two tables in the builder, one of directories and
one of src/guest files, each with its mode and owner. Every destination refuses
a symlink, including one on a parent, so no install is redirected outside the
image. The final inspection checks that the image carries no host keys or
machine identity, no usable password or baked authorized_keys, the one doas
rule, the locked package set, the quota modules in its initramfs and no
metadata seal before first boot.

### Build-tool modules

The command scripts own argument handling and workflow. Their private modules
share the command's validated context; sourcing them does not start an operation.

| Module | Responsibility |
| --- | --- |
| [inputs/common.sh](../src/inputs/common.sh) | Input context, configuration checks and lifecycle |
| [inputs/format.sh](../src/inputs/format.sh) | Canonical lock parsing and serialization |
| [inputs/cache.sh](../src/inputs/cache.sh) | Verified blobs, signatures and base extraction |
| [inputs/root.sh](../src/inputs/root.sh) | Offline package materialization and installed-state verification |
| [inputs/lock.sh](../src/inputs/lock.sh) | Networked resolution and lock publication |

### Guest programs

Files in src/guest use the installed command name plus .sh. OpenRC services
use the -service.sh suffix; resource-limits.conf owns the resource policy.
The provider owns installation paths, modes, ownership and scheduling.

Start with [first-boot.sh](../src/guest/first-boot.sh) for host identity, metadata
and storage growth; [app-boundary.sh](../src/guest/app-boundary.sh) for containment;
and [ops-agent.sh](../src/guest/ops-agent.sh) for typed operations. Launch, TLS,
security, backup and projection programs are adjacent files.

Guest programs source [lib.sh](../src/guest/lib.sh) for the App name grammar
and admission rules, the host name grammar, claimed ports, projection
publication, proxy and certificate blocks and the operator container listing.
Names are admitted where they enter (the FIFO, app-deploy, the metadata hostname
and a requested domain). The helpers take already admitted arguments from their
fixed callers, and app-boundary checks the name once per verb. /etc/hostname is
read as written: only first boot writes it, after validation. Publishers keep
their single-writer locks and collection-specific schemas.

## Boot and deployment

First boot obtains the host name and owner SSH key from a fixed set of provider
metadata leaves. It creates host identity, grows the filesystem, configures
ingress and publishes its result. Identity persists across reboots; access
stays closed when a required boot step fails.

The deployment supervisor normalizes an archive transferred over SSH or a
verified upload through one import path, gives the version a stable tag and
launches it through app-launch. The launcher owns mounts, environment, ports
and resource containment. Replacement records the previous image before
stopping it and attempts to restore that version if the new App does not
answer. A failed rollback is recorded and may require operator intervention.

The admin is normally the first deployment and receives the host-name port.
Other Apps and environments use the port registry. The same registry drives
launch, routing and health checks.

## State and operations

Host tools publish versioned TSV projections under /var/lib/ajo-state.
Apps consume read-only mounts of those projections; they do not receive a
Podman socket or arbitrary host command execution.

The admin's optional operations mount carries a FIFO and one read-only receipts
leaf. Lifecycle requests use a closed set of verbs: start, stop, restart,
remove, activate and update. Upload deployment, App configuration and domains
use their own request schemas. Every request with a well-formed ID gets its own
JSON receipt, `<kind>.<id>.json` with kind ops, deploy, config or domain, bound
to the request by that name, its kind, ID and target. HTTP acceptance only
means the request was written to the FIFO; the caller observes the outcome in
its receipt.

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
and material. Activation stores the origin manifest, compares that root-written
file with the expected document and the running container's `APP_URL`,
`AJO_ORIGINS_FILE` and read-only mount, then renders the alias route. The host
does not probe the runtime; Host admission belongs to the runtime. Changes made
outside the supported host flows can leave recorded state stale.

The separate `ajo.domain.request/v1` FIFO schema accepts add, check and remove.
Per-ID receipts and pending TXT challenges cross only the read-only `--ops`
receipts leaf at `/ajo/ops/results`. The shared `ajo.domains.state/v1` projection maps App to
domain and active/detail without challenges. Removal retains sibling aliases and
refuses the persisted or running canonical origin even when the App is stopped.
No domain operation edits environment values, creates provider DNS records or
adds an automatic www alias.

The [Domains tab](../packages/admin/README.md#production-domains) is within each
App's settings beside Secrets. It requires a browser session and global
`config:manage`, with CSRF protection; like every page route, it ignores Bearer
credentials. Reads, writes and private receipt lookup bind the exact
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
the complete size and writes bounded chunks. Recovery and deletion retain ownership
metadata until files are reconciled. A separate deploy endpoint verifies the
ordered SHA-256 of the stored chunks, then records the immutable intent and sends
a typed FIFO request; it never receives a Podman socket. Pending intents pin their source until a validated
private host receipt establishes a terminal result.

The operator-owned app-deploy supervisor shares one replacement path with SSH:
a private durable journal, global mutation lock, versioning, HTTP readiness and
immutable-image rollback. app-import copies the mapped admin chunks or the SSH
archive into a project-quota workspace, verifies their digest and normalizes a
single OCI image in a separate Podman store. Both normalization and
shared-store loading cross a root-owned import cgroup before parsing; the
supervisor drains descendants before continuing. Receipts are mounted only for
operations-capable Apps and never enter the ordinary shared state projection.
This preserves the existing trusted-owner model; it does not establish hostile
multitenancy.

Backup is a separate workload. It needs access to all App databases and a
private signing/spool directory. Keeping those capabilities outside the HTTP
admin also lets capture continue when the admin is redeployed.

## Backup layers

| Layer | Purpose | Evidence it provides |
| --- | --- | --- |
| Host backup-apps/app-restore | Local App-data recovery | Verified local archives and restore path |
| Backup coordinator | SQLite snapshots/deltas, encryption and remote upload | Remote readback of immutable units |

A local archive is not off-host protection. Remote readback is not proof of a
successful restore. The [roadmap](roadmap.md#backup-completion) records the
remaining end-to-end recovery and operational acceptance work.

See [Security](security.md) for the privilege model and
[Operations](operations.md) for actual operator commands.


## App secret replacement

The App Secrets route requires an Owner browser session with global
`config:manage` and CSRF protection. Like every page route, it ignores Bearer
credentials. `APP_URL` remains part
of the Domains and deployment workflow.

A submission replaces the complete desired App environment. The admin creates
one exclusive mode-0600 canonical request under
`/ajo/ops/config/requests`; names omitted from that request are removed. The
operations FIFO carries only the schema, attempt ID and target. Host-owned
journals apply or recover the replacement and publish its receipt. Read-only
views and selected receipts contain names, revision and status,
never values or digests. Route SSE tracks `app-config:<target>`.
