# Admin

The administration App for an ajo-server host. It runs on ajo-engine and consumes
published ajo-kit packages. It is private and is deployed separately from the
HostImage.

## Responsibilities

- Host inventory, metrics and boot-state projections.
- App lifecycle controls, versions, logs and data views.
- Passkey sign-in, invitations and scoped access.
- Mail configuration and persistent alert transitions.
- Correlated feedback for typed host operations, including security updates.
- Owner-managed production domains with DNS ownership checks and explicit origins.
- Per-App secret replacement with write-only values and correlated host results.

The admin is rootless, but it has platform privileges when granted the
operations FIFO and host projections. It never receives a Podman socket.
See [Security](../../docs/security.md).

## Source map

| File or directory | Owns |
| --- | --- |
| [src/wares.ts](src/wares.ts) | Authentication configuration and account bootstrap |
| [src/(app)/handler.ts](src/(app)/handler.ts) | Host sampling, projections and live payloads |
| [src/(app)/operate.ts](src/(app)/operate.ts) | Validated and authorized host operation requests |
| [src/ops.ts](src/ops.ts) | FIFO submission and result parsing |
| [src/domains.ts](src/domains.ts), [src/domain-ops.ts](src/domain-ops.ts) | Closed domain contracts and private host adapter |
| [src/uploads.ts](src/uploads.ts) | Scoped binary upload reservations, chunks and recovery |
| [src/alerts.ts](src/alerts.ts) | Incident evaluation and transition state |
| [src/mailer.ts](src/mailer.ts) | Private mail configuration and sending |
| [src/host.ts](src/host.ts) | Host payload types, parsers and formatters |
| [db/migrations](db/migrations) | Admin-owned schema changes |
| [runtime](runtime) | Sealed account-backup entry |
| [tests](tests) | Unit, rendering, protocol and engine tests |

Route components render server payloads. Host reads belong in handlers and
sampling modules. Live changes use ajo-kit's topic/SSE mechanism; browser
components must not maintain a second host inventory.

## Deployment tokens

The `/tokens` screen lets a signed-in account create and revoke its own
credentials. Creation selects one App base name, including production, staging
and previews, and fixes the permission to `apps:deploy` with a 90-day lifetime.
A global operator may name an App before its first deployment; a team member
must currently hold deployment permission for that exact App.

The credential appears only in the creation response. Lists contain metadata,
expiry and last use; revocation remains available after App access is lost.
Management requires a browser session and refuses bearer credentials, including
requests that also carry a cookie. Existing lifecycle actions still require
`apps:operate`.

The admin pins published `ajo-kit` 0.3.1, `ajo-kit-auth` 0.6.0 and
`ajo-kit-mail` 0.3.0. Their registry integrities match the inspected release
artifacts, and the workspace installs them with strict peer checks. Apply
package and project migrations before starting the updated admin.

## Production domains

`/domains` requires a browser session with the global `config:manage` grant
(the Owner role). Bearer credentials are refused even alongside a session
cookie, and unsafe requests use the existing CSRF middleware. Deployment tokens
cannot configure domains.

Register one exact lowercase domain per production App. The host namespace,
staging and previews are reserved; `www` is not added automatically. The host
issues a one-hour TXT challenge at `_ajo.<domain>`, containing the complete
`ajo-domain=<proof>` value in one string. **Get TXT** returns the current challenge
or asks the host to renew an expired one. Point the domain to this host and
explicitly prepare the App env-file and running container with
`APP_URL=https://<domain>` before **Check and activate**. The admin never reads
or changes environment values. It shows the required origin and the host's
observed match status; routing and an exact successful certificate projection
must both confirm activation before the screen links the domain.

Removal requires typing the exact domain. First move the running App to its
replacement origin; the host refuses retirement while it still uses this one.
The host owns registration, TLS, recovery and retirement. The admin writes no
domain state to SQLite and performs no provider DNS automation.

FIFO submission returns a local route URL containing only its random ID and
exact operation/App/domain tuple. The authorized loader reads that private
receipt on host/SSE updates, including after reload. No result is inferred from
submission, no operation is retried automatically, and missing or invalid
receipts leave completion unconfirmed. Receipts expire after 24 hours. The
read-only mounts are `/ajo/state/domains/domains.tsv` and `/ajo/ops/domains`;
the latter is required alongside the operations FIFO. `AJO_DOMAINS_FILE` is the
development override for the public projection. The challenge never enters the
public projection. App-scoped certificate views admit a custom name only through
an active exact domain/App association.

## Upload receiver

The bearer API stores a bounded artifact before a separate deployment request. It
requires an exact `app:<base>` credential and current `apps:deploy` permission.
Browser sessions and global tokens are refused, including Owner credentials.
A target is the base name or one environment label followed by that base.
Every upload belongs to both the account and the credential that created it.

| Request | Contract |
| --- | --- |
| `POST /api/uploads` | JSON `{target, size, sha256}` reserves space; returns 201 with an opaque `id`, `offset: 0`, expiry and limits. SHA-256 is lowercase hex. |
| `GET /api/uploads/:id` | Returns the originating credential's receipt and current offset. |
| `PUT /api/uploads/:id` | `application/octet-stream`, no content encoding, and decimal `Upload-Offset`; sends exactly the next 512 KiB chunk, or the shorter final chunk. |
| `POST /api/uploads/:id` | Verifies the complete stored SHA-256 and returns `state: "ready"`; incomplete bytes fail. |
| `DELETE /api/uploads/:id` | Removes receiving or ready files and releases the reservation; returns 204. |

The last committed chunk can be retried byte-for-byte without rewriting it.
Other overlaps, gaps and an already active operation on the same upload return
409. Competing maintenance or admission returns a transient 503 and can be retried.
Foreign or missing IDs return 404. PUT authorizes before reading its bounded
body and refreshes authentication, permission and expiry before writing.
Responses use `Cache-Control: no-store`; they expose no storage path or token.

An artifact is at most 128 MiB, with one retained upload per account and four
globally. Receiving, ready and unfinished deletion all retain the reservation.
The fixed upload lifetime is 15 minutes; activity does not extend it. A pending
deployment pins its source and reservation until a verified terminal result. Creation accounts
for all unreceived reservations and leaves a 64 MiB free-space reserve. Writes
check the reserve again. Quota exhaustion returns 429, insufficient space 507,
and unavailable or contaminated storage 503.

Migration `0005_uploads` owns metadata. The single admin process stores exclusive
0600 chunks in a newly created 0700 `uploads` directory under `AJO_DATA`
(default `/ajo/data`). It synchronizes each file before committing its offset.
Before admitting the first request after startup, it reconciles files against
metadata, removes orphan or uncommitted chunks and rehashes ready uploads.
Sources protected by active requests or pending deployments are preserved for
their current custodian; maintenance does not rehash or remove their chunks.
Cleanup marks a row as deleting before removing files; failure keeps it charged.
Do not edit this private directory. Unrecognized entries are preserved and
block the receiver. Expiry cleanup runs on receiver requests, including the
first request after restart; it has no background deletion deadline. An awaiting
body keeps its upload busy until the transport resolves or rejects the read.
The host nginx configuration streams `/api/uploads` request bodies to the admin
and limits each body to 512 KiB, for both HTTP and TLS. This policy belongs only
to the admin virtual host. Runtime and proxy timeouts remain separate limits;
verify their combined behavior with the deployed artifact before external rollout.

A ready receipt confirms stored bytes only. It does not run an image.

## Deployment requests

`POST /api/uploads/:id/deploy` takes no body. It records an immutable intent before
sending the typed host request, using the upload ID as its idempotency key.
`GET /api/uploads/:id/deploy` observes that intent and never submits host work.
Both require the originating account and token, exact App scope and current
`apps:deploy`; POST refreshes authentication again immediately before FIFO dispatch.
The API refuses admin/host targets, and the host also protects port 8080 and Apps
with operations or backup mounts.

POST returns 202 for `submitted` or `running`, and 200 for `succeeded`, `failed`,
`refused` or `interrupted`. An explicit retry keeps the original tuple and deadline;
a terminal retry only returns the recorded result. Submission is not success.
The host must accept new work within 120 seconds of intent creation. That deadline
is admission time, not a promise that deployment has completed by then.

A receipt contains id, target, size, sha256, created, deadline, state, detail,
version and finished. `deadline` is UNIX seconds; `created` and `finished` are
milliseconds, with finished 0 until terminal. Private TSV host receipts bind all
immutable fields and are available only through the operations mount. No host
paths, credentials or preview-link secrets enter the public JSON.

Migration `0006_deployments` stores intents independently of upload/account/token deletion.
The admin retains terminal results for one hour and admits at most 16 retained
intents per account and 256 globally. Pending intents are never expired by inference.
Their source rejects mutation and deletion. Upload maintenance reads and validates
host receipts to settle pins, including after credential revocation, without
resubmitting work. Missing results remain unconfirmed; IO/parser failures prevent
cleanup. A lost or never accepted request may require operator reconciliation.

The host serializes deployments, lifecycle changes and preview retirement. Its
private importer verifies the copied bytes and normalizes one linux/amd64 image
with `USER 1000:1000` before shared-store loading. Parsing runs with a 512 MiB / 16,384 inode
workspace, 256 MiB memory, half a CPU and 128 processes. The host journals phases before
replacement, keeps the previous immutable image for rollback, checks HTTP readiness
and retains the newest three version tags. Rollback restores an image, never data
or migrations; a failed rollback requires an operator.

The [deployment plugin](../ajo-kit-server/README.md) provides `kit deploy --token`
and receipt observation with `--resume`. Local integrated deployment, admin bundle
and packaged CLI contract tests pass. Native deployment, a simulated external
consumer and anonymous npm installation passed their recorded acceptance; the
first human developer's environment remains a separate checkpoint.
See the [roadmap](../../docs/roadmap.md#deployment-for-external-developers).

## Develop and build

From the repository root:

~~~sh
pnpm --filter admin dev
pnpm --filter admin typecheck
pnpm --filter admin test
pnpm --filter admin build
~~~

Node is only the development/test host. For a production bytecode artifact,
provide the pinned compiler to kit build; see [Development](../../docs/development.md).

[admin-host](../admin-host/README.md) supplies the host interface. Its Node
adapter lets tests run without pretending that Node is a production runtime.

## Deploy and configure

Use the [.oci/admin](../../.oci/admin) context with compiled App and backup
artifacts. [Operations](../../docs/operations.md) describes staging, the required
environment file and deployment with --ops.

The engine requires production mode, APP_URL, APP_SECRET and its data root.
Production environment is immutable: the development APP_URL fallback cannot
repair missing host configuration after engine startup.

The first account is created through a single-use invitation written to the
App log after migrations. Use the public HTTPS origin for the passkey ceremony.
The host projection normally supplies the relying-party name; localhost and
public-domain credentials are distinct.

Configure the mail channel in Configuration and verify it with a probe.
An unconfigured channel leaves incidents visible in the panel but cannot email
them. Alerts persist their transition state so a redeploy does not reopen
every active incident.

## Operations and backup

A submitted action is not completed work. The UI waits for a matching
ops-result id, shows errors and reports an unconfirmed timeout instead of
silently retrying. Security updates may require a host reboot.

The separate account-backup artifact is compiled from
[runtime/backup.descriptor.json](runtime/backup.descriptor.json) and placed at
/backup in the admin OCI. Run it with /bin/ajo-engine. It exports and verifies
the database copy; App-data and off-host backups have separate owners.

Use [Operations](../../docs/operations.md) for commands and
[the backup package](../backup/README.md) for the coordinator. Test restoration
in a separate data directory rather than overwriting live data.


## Per-App secret replacement

Owners with a current browser session and the global `config:manage` grant can
open an App's Secrets screen. Unsafe submissions use CSRF protection. Bearer
credentials, including a Bearer header beside a valid cookie, are refused.

Each submission is the complete desired name/value set. Names omitted from the
submission are removed. Values are write-only in the admin and remain in
mode-0600 host custody; views, receipts and SSE never return them. `APP_URL`
stays under the Domains and deployment workflow.

The admin writes one exclusive mode-0600 request and sends only its schema,
attempt ID and target through the host FIFO. It waits for the result correlated
to that attempt and reports an absent result as unconfirmed. Public views,
receipts and SSE refresh contain names, revision and status without values or
digests; the live topic is `app-config:<target>`.

This is an implemented administration workflow. The
[roadmap](../../docs/roadmap.md) owns current image, deployment, recovery and
live-provider acceptance.
