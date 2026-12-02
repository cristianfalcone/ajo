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
| [src/release.sh](../src/release.sh) | Release signature and verification |
| [src/providers/digitalocean.sh](../src/providers/digitalocean.sh) | Image assembly, install tables and root inspection |
| [src/guest](../src/guest) | Installed host programs and configuration |
| [src/measure.sh](../src/measure.sh) | Read-only host measurements |
| [packages/admin](../../packages/admin/README.md) | Administration App |
| [packages/admin-host](../../packages/admin-host/README.md) | Admin host capability adapter |
| [packages/ajo-kit-server](../../packages/ajo-kit-server/README.md) | App deployment |
| [packages/backup](../../packages/backup/README.md) | The bkp coordinator |
| [canary](../canary) | Receipt-based cleanup and verification for live test sessions |
| [tests](../tests) | Shell contracts and the image boot harness |

## HostImage build

The reviewed base and trust roots are in [inputs.conf](../src/inputs.conf).
[The profile](../src/providers/digitalocean.conf) selects direct packages.
[inputs.lock](../src/inputs.lock) pins the signed base and its signature, both
trust keys, the signed indexes and the exact package closure by SHA-256 and
size. Package counts and versions should be read from that lock or a built
manifest, not copied into prose.

build.sh loads nothing from the checkout. It refuses a dirty checkout, resolves
HEAD once to a commit and writes that commit's src blobs, as stored and without
attributes or filters, into a private workspace, refusing any entry that is not
a regular file. Beside them it copies the admin archive
[admin.sh](../src/admin.sh) prepared from the same commit outside the builder,
with the SHA-256 recorded for it. Everything else runs from that copy: image.sh
checks the builder, enters private mount and network namespaces, hashes the
builder packages and tools, verifies the input cache, assembles the root,
inspects it and publishes a release directory named by its tag. The build
identity binds the commit, its tree, the admin archive's SHA-256 and the
builder identity.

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
| [inputs/root.sh](../src/inputs/root.sh) | Lock checks, verified staging from the cache, offline materialization and the installed set |
| [inputs/lock.sh](../src/inputs/lock.sh) | Networked resolution, signature checks and lock publication |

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
stays closed when a required boot step fails. It writes the host key's
fingerprint, as `ssh-ed25519 SHA256:<fingerprint>`, to
`/var/lib/ajo-state/host-keys`, which the host name's TLS block serves at
`/.well-known/ajo/host-keys`.

The optional `user-data` leaf selects the ACME authority. Without it (the
service answers 404, or an empty leaf) the host uses Let's Encrypt. With it,
the leaf is data in one format of at most 8 KiB, printable ASCII:

~~~text
acme_directory https://<address>[:<port>]/<path>
-----BEGIN CERTIFICATE-----
<base64, at most 64 characters a line>
-----END CERTIFICATE-----
~~~

The first line names the ACME directory, and the one certificate after it is
the root that authenticates that server (a local host's CA). First boot renders
the `local` authority with that URL and installs the root as
`/etc/acme/local-root.pem`; a boot without user-data removes it. The leaf is
read on every boot, and anything else in it keeps access closed.

After the OpenRC services, local.d clears podman's runroot, recovers deployment
journals and resumes the recorded Apps, then
[admin-install](../src/guest/admin-install.sh) recovers deployment journals
again under its lock and deploys the admin archive the image carries when the
host is ready, no admin container exists and the host has never had one. It
runs in local.d because an OpenRC service ordered after local starts before
local.d has run.

The deployment supervisor normalizes an archive transferred over SSH or a
verified upload through one import path, gives the version a stable tag and
launches it through app-launch. The launcher owns mounts, environment, ports
and resource containment. Replacement records the previous image before
stopping it and attempts to restore that version if the new App does not
answer. A failed rollback is recorded and may require operator intervention.

The port registry gives port 8080, which the host name's own vhost proxies to,
to the admin alone, whenever it is deployed. Every other App and environment
claims the lowest free port from 8081 to 9079 and receives its own vhost at
`<app>.<host>` as the last readiness step of its deployment. A registry that
breaks this rule fails the claim. The same registry drives launch, routing and
health checks. On the hosts Ajo targets, memory binds before the range: every
App has its own ceiling (resource-limits.conf), and all of them but the admin
share one more, MemTotal minus the host reserve, on the `/ajo` cgroup. An
overcommit is reclaimed and then OOM-killed inside `/ajo`; the admin runs under
`/ajo-admin`, outside it, beside nginx, sshd and the host's own work, all of
which share the reserve, [sized from their peaks](security.md#app-isolation),
and a global OOM takes it last. No deployment is refused for memory: the kernel
ceiling is the only bound.

[renew-cert.sh](../src/guest/renew-cert.sh) owns certificates, one per name. A
deployment requests its name's certificate after the route is live (`nginx -s
reload` returns before the new workers run, so app-vhost returns only once nginx
answers the name on loopback with the random marker of the block it just
rendered, so a redeployed preview's previous link no longer opens it); a
per-minute job requests the host's own until it exists, skipping a minute
while the previous run still holds its lock; a 15-minute run renews every name
and retries failures with a backoff kept in root's
`/var/lib/ajo-domains/retry.tsv`. A name without a certificate is requested
only after a self-probe by name reaches the host's nginx; a name under
`localhost`, which no resolver on the host answers, is probed on 127.0.0.1 by
that name (RFC 6761 makes such names loopback). When the local root
exists, acme-client runs with `SSL_CERT_FILE` naming it and `SSL_CERT_DIR` an
empty directory, so it trusts that root alone. Each port 80 block
includes `/etc/nginx/ajo-https/<name>.con[f]` (a glob that matches only that
file) inside its proxied location and the admin's nested upload location, and
renew-cert keeps one redirect there for exactly the names the TLS site serves.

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

## Domains and App secrets

[app-domain.sh](../src/guest/app-domain.sh) owns up to eight exact custom domains
per production App beside its generated `https://<app>.<host>` address, in the
private root registry `/var/lib/ajo-domains/state.json` (at most 152
registrations per host). A one-hour TXT challenge under `_ajo.<domain>` proves
ownership before routing or issuance. The launcher mounts the App's root-owned
origin directory read-only at `/ajo/origin` and sets
`AJO_ORIGINS_FILE=/ajo/origin/origins.json`; the bounded `ajo.origins/v1`
manifest lists the generated address and verified aliases, the canonical
`APP_URL` included. The runtime admits the request Host against that manifest,
browser writes must match the current address, forwarded headers do not widen
it, and cookies and passkey scope stay with `APP_URL`. Activation checks the
root-written manifest against the expected document and the running
container's `APP_URL`, `AJO_ORIGINS_FILE` and read-only mount, then renders the
alias route; the host does not probe the runtime. Domain writes hold the deployment lock before the ingress
lock and keep an undo record until reload and durable commit; boot and the next
mutation reconcile interrupted work. Verified ownership survives App
replacement, and renewal uses the port registry, so an absent container does
not withdraw TLS.

Domains and App secrets share the host operations boundary: session-authorized
admin actions submit immutable requests, host-owned state and correlated
receipts are the source of truth, and public projections contain only names and
status. A Secrets submission is a patch: one exclusive mode-0600 request under
`/ajo/ops/config/requests` names the values to set and the names to remove, and
names it omits are kept. The FIFO carries only the schema, attempt ID and
target; host journals apply or recover the change. For a name no container
runs, the change only stores the file, which the first deployment reads. [Security](security.md)
states who may configure either, the [admin](../../packages/admin/README.md) owns
their screens and [Operations](operations.md) the operator steps.

## App runtime and code ownership

The admin uses Ajo TSX, ajo-kit loaders/actions, SQLite and Kysely. Route
handlers read durable server state; SSE updates render that state. Browser
components do not implement a second host inventory or control plane.

admin-host resolves to runtime:app, runtime:fs and runtime:ipc in engine builds,
and to a Node adapter for development/tests. Its separate package supports
conditional exports; it is bundled into the admin, not deployed separately.

Token deployments reach the admin's
[upload receiver](../../packages/admin/README.md#upload-receiver), which stores
bounded chunks under its data root and, after verifying their SHA-256, records
an immutable intent and sends a typed FIFO request; it never receives a Podman
socket. The operator-owned app-deploy supervisor shares one replacement path
with SSH: a private durable journal, global mutation lock, versioning, HTTP
readiness and immutable-image rollback. app-import copies the mapped admin
chunks or the SSH archive into a project-quota workspace, verifies their digest
and normalizes a single OCI image in a separate Podman store; normalization and
shared-store loading run inside a root-owned import cgroup that the supervisor
drains before continuing. This preserves the trusted-owner model; it does not
establish hostile multitenancy.

## Backup layers

Backup is a separate workload. The bkp coordinator needs access to all App
databases and a private signing/spool directory; keeping those capabilities
outside the HTTP admin also lets capture continue when the admin is redeployed.

| Layer | Purpose | Evidence it provides |
| --- | --- | --- |
| Host backup-apps/app-restore | Local App-data archives and restoration for every App, the admin included | Verified local archives and restore path |
| bkp coordinator | SQLite snapshots/deltas, encryption and remote upload | Remote readback of immutable units |

A local archive is not off-host protection. Remote readback is not proof of a
successful restore. The [roadmap](roadmap.md#backup-completion) records the
remaining end-to-end recovery and operational acceptance work.

See [Security](security.md) for the privilege model and
[Operations](operations.md) for actual operator commands.
