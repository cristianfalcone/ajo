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
See [Security](../../server/docs/security.md).

## Source map

| File or directory | Owns |
| --- | --- |
| [src/wares.ts](src/wares.ts) | Authentication configuration and account bootstrap |
| [src/(app)/handler.ts](src/(app)/handler.ts) | Host sampling, projections and live payloads |
| [src/(app)/operate.ts](src/(app)/operate.ts) | Validated and authorized host operation requests |
| [src/scope.ts](src/scope.ts) | What a scoped developer's payloads may carry |
| [src/files.ts](src/files.ts), [src/path.ts](src/path.ts) | Host paths under `/ajo` (`AJO_ROOT` relocates them for development and tests), reads, directory watches and path joins |
| [src/projection.ts](src/projection.ts) | Shared projection header, result, reason and row rules |
| [src/apps.ts](src/apps.ts), [src/group.ts](src/group.ts), [src/images.ts](src/images.ts), [src/ports.ts](src/ports.ts), [src/previews.ts](src/previews.ts) | Apps, their environments, images, ports, URLs and previews from host projections |
| [src/certs.ts](src/certs.ts), [src/contain.ts](src/contain.ts), [src/backup.ts](src/backup.ts), [src/security.ts](src/security.ts), [src/usage.ts](src/usage.ts) | Certificate, containment, local backup, security and data-usage projections |
| [src/logs.ts](src/logs.ts), [src/metrics.ts](src/metrics.ts) | Bounded log windows and metric history |
| [src/hostops.ts](src/hostops.ts), [src/ops.ts](src/ops.ts) | FIFO requests, per-request private receipts and lifecycle results |
| [src/env.ts](src/env.ts) | App configuration requests, views and receipts |
| [src/domains.ts](src/domains.ts), [src/domain-ops.ts](src/domain-ops.ts) | Closed domain contracts and private host adapter |
| [src/uploads.ts](src/uploads.ts) | Scoped binary upload reservations, chunks and recovery |
| [src/deployments.ts](src/deployments.ts), [src/receipts.ts](src/receipts.ts) | Deployment submission and observation, stored intents and their host results |
| [src/data.ts](src/data.ts) | Admin tables over the kit's database handle |
| [src/alerts.ts](src/alerts.ts) | Incident evaluation and transition state |
| [src/mailer.ts](src/mailer.ts) | Private mail configuration and sending |
| [src/host.ts](src/host.ts) | Host payload types, parsers and formatters |
| [src/layout.tsx](src/layout.tsx), [src/(app)/layout.tsx](src/(app)/layout.tsx), [src/(app)/search.tsx](src/(app)/search.tsx), [src/app.css](src/app.css) | The frame that keeps the page through a navigation, the signed-in shell (sidebar, trail, command search whose dialog loads on first use, stream health, theme) and Playa's fonts |
| [src/header.tsx](src/header.tsx), [src/operation.tsx](src/operation.tsx), [src/parts.tsx](src/parts.tsx), [src/status.tsx](src/status.tsx) | Shared screen pieces: the page header that gives every page its one `h1`, the page frame and its sections, operation tracking, lifecycle and removal controls, section links, one-time secrets, projection alerts and a deployment's state |
| [src/ceremony.ts](src/ceremony.ts) | Browser passkey ceremonies for sign-in and invitation claims |
| [db/migrations](db/migrations) | Admin-owned schema changes |
| [tests](tests) | Unit, rendering, protocol and engine tests, and the task walkthrough |

Route components render server payloads. Host reads belong in handlers and
sampling modules. Live changes use ajo-kit's topic/SSE mechanism; browser
components must not maintain a second host inventory.

## Deployment tokens

The sidebar's Account section links to Profile (`/account/profile`) and
Access tokens (`/account/tokens`), two pages with no tabs between them. The
profile lets the account edit its display name and see its email and roles.
Access tokens lets a signed-in account create and revoke its own credentials.
Creation selects one App base name, including production, staging and
previews, and fixes the permission to `apps:deploy` with a 90-day lifetime.
A global operator may name an App before its first deployment; a team member
must currently hold deployment permission for that exact App.

The credential appears only in the creation response, on a navy panel with its
copy action, until the account chooses Done or leaves the page. Lists contain
metadata, expiry and last use; revocation remains available after App access is
lost.
Management requires a browser session; like every page route, it ignores bearer
credentials, which authenticate only `/api`. Existing lifecycle actions still require
`apps:operate`.

The admin consumes published `ajo-kit`, `ajo-kit-auth` and `ajo-kit-mail` at
the exact versions its package.json pins. Apply package and project migrations
before starting the updated admin.

## Production domains

`/apps/<app>/settings/domains` is the Domains section of App settings, beside
Secrets; the App's page links both. It requires an Owner browser session, as [Security](../../server/docs/security.md#admin-credentials-and-app-visibility)
states. Every read and operation is bound to the App named in the route.

Each App retains its automatic `https://<app>.<host>` address. Add up to eight
exact lowercase custom domains alongside it; each address keeps its own URL.
The host namespace, staging, previews and platform workloads are reserved, and
`www` is a separate registration. **Add domain** opens a dialog (a drawer on a
phone) that takes the name, then shows the one-hour TXT challenge the host
issues at `_ajo.<domain>`, with the complete `ajo-domain=<proof>` value in one
string. Point the domain to the host, publish the record and choose **Verify
domain**; a refusal stays in the dialog and says what to change in DNS. For a
domain added earlier, **Verify** in its row opens the same dialog, where **Show
TXT record** returns the current challenge or asks the host to renew an expired
one. Routing and an exact
successful certificate projection must both confirm activation before the screen
links the domain.

The host supplies the App's allowed origins. Adding an alias does not rewrite
`APP_URL`; its existing canonical value remains available for links generated by
the App. Activation checks that the running container has the configured
`APP_URL`, `AJO_ORIGINS_FILE` and the read-only origin mount before it routes
the alias; the host does not probe the App, because Host admission belongs to
the runtime. Forms use the address currently open in the browser. Sessions and
passkeys still follow their cookie and relying-party scope; adding an unrelated
domain does not transfer sign-in to it.

Removal requires typing the exact domain and preserves the other addresses.
A domain used as the App's configured canonical `APP_URL` cannot be removed until
an operator changes that setting and deploys the replacement. The host owns
registration, TLS, recovery and retirement. The admin writes no domain state to
SQLite and performs no provider DNS automation.

FIFO submission returns a local route URL containing only its random ID and
exact operation/App/domain tuple. The authorized loader reads that private
receipt on host/SSE updates, including after reload. No result is inferred from
submission, no operation is retried automatically, and missing or invalid
receipts leave completion unconfirmed. Receipts expire after 24 hours. The
read-only mounts are `/ajo/state/domains/domains.tsv` and the receipts leaf
`/ajo/ops/results`; the latter is required alongside the operations FIFO. The challenge never enters
the public projection. App-scoped certificate views admit a custom name only
through an active exact domain/App association.

## Per-App secret replacement

`/apps/<app>/settings/secrets` is the Secrets section of App settings. Like
Domains, it requires an Owner browser session.

Each submission is a patch of one name: **Change** on a row sets its value from
an empty field, **Add secret** takes a new name and its value, and **Remove**
removes the name after a confirmation. Names a submission does not mention are
kept. The table masks every value, and the field is emptied before the request
is sent. Values are write-only in the admin and remain in mode-0600 host
custody; views, receipts and SSE never return them. Protected platform names
the host lists, such as `APP_URL`, are shown read-only; `APP_URL` is not changed
when adding aliases.

An App can take its secrets before its first deployment. The Apps screen
shows the Owner **Not deployed yet**: the production Apps whose configuration
view has no container, and a name field that opens that App's Secrets section.
Until the host publishes the App's first view, a submission names no
revision; the host accepts that only while no view exists. For a name no
container runs, the host stores the file without a launch, and its view counts
as applied.

The admin writes one exclusive mode-0600 request and sends only its schema,
attempt ID and target through the host FIFO. It waits for the receipt of that
attempt and reports an absent receipt as unconfirmed. Public views,
receipts and SSE refresh contain names, revision and status without values or
digests; the live topic is `app-config:<target>`.

## Upload receiver

The bearer API stores a bounded artifact before a separate deployment request. It
requires an exact `app:<base>` credential and current `apps:deploy` permission.
Browser sessions and global tokens are refused, including Owner credentials.
A target is the base name or one environment label followed by that base.
Every upload belongs to both the account and the credential that created it.

| Request | Contract |
| --- | --- |
| `POST /api/uploads` | JSON `{target, size, sha256}` reserves space; returns 201 with an opaque `id`, `offset: 0` and expiry. SHA-256 is lowercase hex. |
| `PUT /api/uploads/:id` | `application/octet-stream`, no content encoding, and decimal `Upload-Offset`; sends exactly the next 512 KiB chunk, or the shorter final chunk. |
| `DELETE /api/uploads/:id` | Removes the stored chunks and releases the reservation; returns 204. |

The last committed chunk can be retried byte-for-byte without rewriting it.
Other overlaps, gaps and an already active operation on the same upload return
409. Competing maintenance or admission returns a transient 503 and can be retried.
Foreign or missing IDs return 404. PUT authorizes before reading its bounded
body and refreshes authentication, permission and expiry before writing.
Responses use `Cache-Control: no-store`; they expose no storage path or token.

An artifact is at most 128 MiB, with one retained upload per account and four
globally. Stored bytes and unfinished deletion both retain the reservation.
The fixed upload lifetime is 15 minutes; activity does not extend it. A pending
deployment pins its source and reservation until a verified terminal result. Creation accounts
for all unreceived reservations and leaves a 64 MiB free-space reserve. Writes
check the reserve again. Quota exhaustion returns 429, insufficient space 507,
and unavailable or contaminated storage 503.

Migration `0005_uploads` owns metadata. The single admin process stores exclusive
0600 chunks in a newly created 0700 `uploads` directory under `AJO_DATA`
(default `/ajo/data`). It synchronizes each file before committing its offset.
Before admitting the first request after startup, and again after any storage
failure, it reconciles files against metadata, removes orphan or uncommitted
chunks and discards uploads whose committed chunks are missing or short.
Sources protected by active requests or pending deployments are preserved for
their current custodian; maintenance does not remove their chunks.
Cleanup marks a row as deleting before removing files; failure keeps it charged.
Do not edit this private directory. Unrecognized entries are preserved and
block the receiver. Expiry cleanup runs when a reservation is created and when
an expired upload's own request arrives; it has no background deletion deadline. An awaiting
body keeps its upload busy until the transport resolves or rejects the read.
The host nginx configuration streams `/api/uploads` request bodies to the admin
and limits each body to 512 KiB, for both HTTP and TLS. This policy belongs only
to the admin virtual host. Runtime and proxy timeouts remain separate limits;
verify their combined behavior with the deployed artifact before external rollout.

An upload receipt confirms stored bytes only. It does not run an image.

This API and the [deployment plugin](../ajo-kit-server/README.md)'s token
client move together. Since ajo-kit-server 0.2.0 the client submits after its
last chunk, and this admin has no completion request
(`POST /api/uploads/:id`), which ajo-kit-server 0.1.1 sends: 0.1.1 cannot
deploy to it, and an older admin that requires completion refuses a
submission from 0.2.0 or later.

## Deployment requests

`POST /api/uploads/:id/deploy` ignores any body. The first submission requires every
byte, then hashes the stored chunks under the upload's lock; a mismatch removes the
upload and returns 422 without recording anything. A matching digest records an
immutable intent before sending the typed host request, using the upload ID as its
idempotency key.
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
version, url, https and finished. Once the host confirms success, `url` is the
App's generated address and `https` its HTTPS state, `ready` or `pending <reason>`
with the reason from the name's certificate row (such as `name_unreachable` while
DNS does not point at the host), or `renewal_interrupted` when the deployment was
interrupted before the certificate request answered; both are otherwise empty. `deadline` is UNIX seconds; `created` and
`finished` are milliseconds, with finished 0 until terminal. Private host receipts are bound to
the deployment by file name, ID and target, and are available only through the
operations mount. No host
paths, credentials or preview-link secrets enter the public JSON.

Migration `0006_deployments` stores intents independently of upload/account/token deletion,
`0007_deployment_url` adds their URL and `0008_deployment_https` their HTTPS state.
The admin retains terminal results for one hour and admits at most 16 retained
intents per account and 256 globally. Pending intents are never expired by inference.
Their source rejects mutation and deletion. Upload maintenance reads and validates
host receipts to settle pins, including after credential revocation, without
resubmitting work. Missing receipts remain unconfirmed; IO/parser failures prevent
cleanup. A lost or never accepted request may require operator reconciliation.

The host serializes deployments, lifecycle changes and preview retirement. Its
private importer verifies the copied bytes and normalizes one linux/amd64 image
with `USER 1000:1000` before shared-store loading, inside the import cgroup and
workspace quota that [resource-limits.conf](../../server/src/guest/resource-limits.conf)
sets. The host journals phases before
replacement, keeps the previous immutable image for rollback, checks HTTP readiness
and retains the newest three version tags. Rollback restores an image, never data
or migrations; a failed rollback requires an operator.

The [deployment plugin](../ajo-kit-server/README.md) provides `kit deploy`, by
App token or SSH, and token receipt observation with `--resume`. The
[roadmap](../../server/docs/roadmap.md#deployment-for-external-developers) owns the
remaining acceptance.

## Develop and build

From the repository root:

~~~sh
pnpm --filter admin dev
pnpm --filter admin typecheck
pnpm --filter admin test
pnpm --filter admin build
~~~

Node is only the development/test host. kit build seals the production bytecode
with the engine pair this package pins; see [Development](../../server/docs/development.md).

The [task walkthrough](tests/walkthrough/README.md) drives the screens through
the operator's tasks on a fixture host and measures each route's shipped client:

~~~sh
pnpm --filter admin walkthrough
pnpm --filter admin size
~~~

[admin-host](../admin-host/README.md) supplies the host interface. Its Node
adapter lets tests run without pretending that Node is a production runtime.

## Deploy and configure

The HostImage ships the admin: [admin.sh](../../server/src/admin.sh) prepares its OCI
archive, and the host deploys it at boot with --ops.
[Operations](../../server/docs/operations.md#the-shipped-admin) describes the install
and a replacement over SSH.

The engine requires production mode, APP_URL, APP_SECRET and its data root.
In development, kit dev loads APP_URL and the other settings from `.env`.

The first account is created through a single-use invitation that the engine
writes to the App log after migrations. Use the public HTTPS origin for the
passkey ceremony. `kit dev` does not run the bootstrap hook; locally, the
[task walkthrough](tests/walkthrough/README.md) shows how to mint that
invitation by calling it after `kit migrate up`.
The host projection normally supplies the relying-party name; localhost and
public-domain credentials are distinct.

Passkeys require user verification: registration and sign-in ask for a PIN or
biometric, and a presence-only credential (a security key without a PIN) is
refused. The admin adds passkeys only by claiming an invitation: an Owner
invites a new Owner in People, and that invitation is claimed under its own
email with a platform passkey or a security key with a PIN. Invite someone in
People shows the invitation's full claim URL once, with its copy action; closing
the dialog drops it, and an open invitation can then only be revoked. The
bootstrap logs a claim URL only while no account exists.
[Operations](../../server/docs/operations.md#configure-the-admin) describes the
recovery for a host where no Owner can sign in.

Configure the mail channel in Server settings and verify it with a probe.
An unconfigured channel leaves incidents visible in the panel but cannot email
them. Alerts persist their transition state so a redeploy does not reopen
every active incident.

## Operations and backup

A submitted action is not completed work. The UI waits for the receipt with
its request id, shows errors and reports an unconfirmed timeout instead of
silently retrying. Security updates may require a host reboot.

The admin's data leaf, accounts database included, is archived by the host's
backup-apps and restored by app-restore like any App; the coordinator owns
off-host backups. Use [Operations](../../server/docs/operations.md) for commands and
[the backup package](../backup/README.md) for the coordinator. Test restoration
in a separate data directory rather than overwriting live data.
