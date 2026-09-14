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
package and project migrations before starting the updated admin. Token-based uploads and
`kit deploy --token` remain planned in the [roadmap](../../docs/roadmap.md#deployment-for-external-developers).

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
