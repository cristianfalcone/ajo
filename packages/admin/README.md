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

The admin pins published `ajo-kit` 0.2.0, `ajo-kit-auth` 0.5.0 and
`ajo-kit-mail` 0.2.0. Their registry integrities match the inspected release
artifacts, and the workspace installs them with strict peer checks. Apply
package and project migrations before starting the updated admin.

## Upload receiver

The bearer API stores a bounded artifact for a later deployment stage. It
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
Other overlaps, gaps and concurrent operations on the same upload return 409.
Foreign or missing IDs return 404. PUT authorizes before reading its bounded
body and refreshes authentication, permission and expiry before writing.
Responses use `Cache-Control: no-store`; they expose no storage path or token.

An artifact is at most 128 MiB, with one retained upload per account and four
globally. Receiving, ready and unfinished deletion all retain the reservation.
The fixed lifetime is 15 minutes; activity does not extend it. Creation accounts
for all unreceived reservations and leaves a 64 MiB free-space reserve. Writes
check the reserve again. Quota exhaustion returns 429, insufficient space 507,
and unavailable or contaminated storage 503.

Migration `0005_uploads` owns metadata. The single admin process stores exclusive
0600 chunks in a newly created 0700 `uploads` directory under `AJO_DATA`
(default `/ajo/data`). It synchronizes each file before committing its offset.
Before admitting the first request after startup, it reconciles files against
metadata, removes orphan or uncommitted chunks and rehashes ready uploads.
Cleanup marks a row as deleting before removing files; failure keeps it charged.
Do not edit this private directory. Unrecognized entries are preserved and
block the receiver. Expiry cleanup runs on receiver requests, including the
first request after restart; it has no background deletion deadline. An awaiting
body keeps its upload busy until the transport resolves or rejects the read.
These receiver limits do not measure ingress buffering or establish a complete
request deadline; verify both with the deployed proxy before external rollout.

A ready receipt confirms stored bytes only. OCI validation, host import and
`kit deploy --token` remain in the
[roadmap](../../docs/roadmap.md#deployment-for-external-developers).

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
