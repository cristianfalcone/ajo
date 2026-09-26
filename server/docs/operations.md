# Operations

Host provisioning and App deployment are separate operations. Review
[Security](security.md) before granting an App platform capabilities.

## Build and provision a host

On a prepared disposable Alpine builder with a verified input cache:

~~~sh
doas ./src/build.sh digitalocean
./tests/smoke.sh <release-directory>
~~~

The release contains image.qcow2.bz2, manifest.tsv, inputs.lock and SHA-256/SHA-512
checksum files. Verify the checksums after transferring it. The manifest describes
that build; it does not mean the artifact is signed by a supported release service.

Import the image as a DigitalOcean custom image and create a Droplet with:

- the desired fully qualified host name;
- the owner's SSH public key;
- a region and size suitable for the workload.

Create DNS A records for the host and `*.<host>`, both pointing to its public IP.
For `panel.example.com`, this means `panel.example.com` and
`*.panel.example.com`. Every deployed App then gets `<app>.panel.example.com`;
nginx creates its exact route and the host obtains its certificate automatically.
Unknown names remain unavailable. Provider provisioning and DNS setup are manual;
the product has no general provisioning command. Image import interfaces differ:
decompress the qcow2 when an upload interface does not accept bzip2.

Before the first SSH connection, verify the host-key fingerprint through the
provider console or another trusted channel. A key obtained with ssh-keyscan
is a candidate, not independent proof of identity. Add only the verified key
to known_hosts; deployment does not accept an unknown key for you.

A required first-boot failure keeps access closed. Inspect console output and
the boot result before retrying. Do not bypass the access gate.

## Build App artifacts

Node builds JavaScript; ajo-engine-compiler produces production bytecode.
Use the pinned engine/compiler pair:

~~~sh
pnpm --filter admin exec kit build --compiler /path/to/ajo-engine-compiler
~~~

After compiling the admin and backup artifacts, normalize both output trees before
copying them into `.oci/admin`. The compiler inherits the caller's umask, and the
container runs as UID 1000, so every directory must be traversable and every file
must be readable by that runtime user:

~~~sh
chmod -R a+rX packages/admin/dist/ajo packages/admin/dist/backup
test -z "$(find packages/admin/dist/ajo packages/admin/dist/backup -type d ! -perm -0005 -print -quit)"
test -z "$(find packages/admin/dist/ajo packages/admin/dist/backup -type f ! -perm -0004 -print -quit)"
~~~

The admin's container context is [.oci/admin](../.oci/admin). It expects the
compiled App in artifact/ and the independently compiled backup artifact in
backup/. The base context expects ajo-engine and its CA bundle, staged by
[stage-engine.sh](../stage-engine.sh).

The contexts are explicit generated inputs. Build the base image as
localhost/ajo-base:latest, then build the admin from .oci/admin and save it as
an OCI archive. The generic kit deploy command expects an App Containerfile;
it does not assemble the admin's internal staging directories.

## Configure the admin

The admin OCI declares NODE_ENV=production and AJO_DATA=/ajo/data. Before
launching it, the operator must provide a mode-0600 environment file owned by
ajo-ops at /var/lib/ajo-env/admin.env with the host-specific APP_URL and APP_SECRET.
Rootless Podman reads this file as ajo-ops.

APP_URL must be the public HTTPS origin, for example https://panel.example.com.
Generate and store APP_SECRET securely. Do not put credentials in an OCI image,
repository, command transcript or public state projection.

Deploy the prepared admin archive with the operations capability:

~~~sh
sh packages/ajo-kit-server/deploy.sh admin.oci /path/to/ssh-key ajo-ops@panel.example.com admin --ops
~~~

The SSH helper owns the --ops option; the generic kit deploy CLI does not
expose it. Only trusted platform applications should receive that capability.

At startup the admin applies migrations. If no account or live invitation
exists, its log contains a single-use /claim/... URL. Read it over authenticated
SSH, open it on the public HTTPS origin and register a passkey. Do not retain
the invitation token in documentation or logs outside the host.

The relying-party id and accepted origin normally derive from the host
projection. AJO_RP_ID and AJO_ORIGINS are explicit overrides for controlled
development or recovery. Credentials registered for localhost do not become
credentials for a public domain.

Mail is configured separately in Server settings. An unconfigured channel means
alerts cannot leave the host; it does not disable on-screen incidents.

## Deploy other Apps

Install the [deployment plugin](../packages/ajo-kit-server/README.md) in the App:

~~~sh
kit deploy https://panel.example.com --token /path/to/deployment-token
~~~

Use an App-scoped token from the admin and keep its private file outside the
build context. An operator can instead use `--key` with an SSH target such as
`ajo-ops@panel.example.com`; the two credentials are mutually exclusive.

The git branch selects production, staging or a preview. Both transports pass
one archive to the host's deployment supervisor. The supervisor journals its
identity and previous image before replacement, assigns a named version and
checks HTTP readiness. A failed replacement attempts to restore the previous
image and the last environment revision proven to run with it. After a confirmed
rollback, correct or reapply the desired environment edit and submit a new
deployment. Container rollback preserves the current App data and migrations.

The first replacement of an older App without a configuration revision retains
its unchanged container until the recreated App is ready. If that bootstrap
fails, the original container is restored and the edited host environment is
shown as pending rather than applied. Correct the pending file and retry the
normal deployment; do not edit deployment journals or retained containers.

Starting or restarting checks runtime compatibility when the App has verified
custom domains; an incompatible start or restart is stopped. Activating a stored
version of a stopped App is a journaled deployment: it passes the same readiness,
domain and configuration checks, records the applied revision, and a failure
restores the previous immutable image with that container's own operations
capability. The host refuses to activate an App that holds the operations or
backup capability; deploy an operations App over SSH. The backup coordinator is
not deployed through this path. Inspect the correlated result before retrying. Neither operation
rolls back App data or database migrations.

The admin also implements a separate, App-scoped upload and deployment API.
A verified upload is submitted through `POST /api/uploads/:id/deploy`; its ID
identifies every explicit retry and result. Submission requires the originating
token and its current authority. A 202 response means submitted or running;
only a terminal receipt confirms the host outcome. See the
[admin contract](../packages/admin/README.md#upload-receiver) and the
[remaining acceptance work](roadmap.md#deployment-for-external-developers).

Pending deployments retain their source beyond upload expiry. If the host
receipt remains unavailable, inspect the private journal and operations service
before retrying or removing anything. The host reconciles journals when its
operations agent starts and before the next mutation; interrupted candidates
are not automatically executed again. SSH, typed deployment, lifecycle actions
and preview retirement share the deployment lock.

Avoid editing container flags independently. app-launch and app-resume own
containment, mounts, environment and lifecycle. The port registry owns routing
ports; the admin normally claims the host-name port first.

## Replace App secrets

Open the App's **Settings → Secrets** tab as Owner with a current browser session. Enter the
complete desired name/value set and submit it once; names omitted from that set
are removed. `APP_URL` remains the operator-owned canonical address, changed
through normal deployment, not through Secrets or when adding an alias.

Wait for the result correlated to that submission. A submitted or unconfirmed
result is not completion and must be inspected before retrying. When the host
reports a terminal success, confirm the applied revision and the public list of
names. Values cannot be read back from the admin.

The host records desired and applied revisions around replacement. If an
operation is interrupted, inspect its correlated receipt and journal plus the
current desired/applied state. Recovery preserves a known-ready container or
finishes the new ready container before publishing one applied revision; do not
edit the journal, receipt or retained container by hand. The
[roadmap](roadmap.md) owns current acceptance coverage and remaining deployment
work.

## Custom production domains (host integration)

Every App has a generated address through the host wildcard DNS record. The host
also supports up to eight exact custom names per production App. Open the App's
**Settings → Domains** tab with an Owner browser session. Each alias retains its
URL; no canonical redirect is imposed. The screen requires `config:manage` and
CSRF; Bearer credentials never authenticate it. The [roadmap](roadmap.md) owns acceptance
status. Over the trusted operator SSH session, an explicit request is:

~~~sh
doas /usr/local/libexec/ajo/app-domain request <unique-id> add <app> <domain>
~~~

Read its private result at `/var/lib/ajo-ops/domains/results/<unique-id>.json`.
For a pending registration, publish a TXT record named `_ajo.<domain>` with value
`ajo-domain=<challenge>`, using that result. Keep the complete value in the first
TXT string; a split challenge is unsupported. The token is case-sensitive and
expires in one hour; a new add request refreshes an expired pending challenge.
Point the exact domain's A/AAAA records at the host. The App never receives DNS
provider credentials, and this operation does not change provider records.

Deploy the App with the current kit, auth and deployment-plugin packages so its
artifact supports the host-managed origin manifest. The host mounts that manifest
at `/ajo/origin/origins.json`; do not place it in the App image or edit it manually.
Keep the existing canonical `APP_URL`. If none is configured, launch uses the
automatic address. Then choose **Verify domain**, or submit a fresh request ID
with `check` instead of `add`. Only a confirmed result and active projection
establish activation. `update_required` means the runtime did not acknowledge
multi-origin support; rebuild and redeploy before retrying. Missing DNS, failed
issuance or an unconfirmed reload do not establish success.

Remove a custom address by typing it in the confirmation, or submitting `remove`
with a fresh request ID. Other addresses, data, images and environment values
remain. The host refuses removal of the persisted or running canonical `APP_URL`,
even if the container is stopped or absent. To retire that address, first change
the operator env-file and deploy the replacement. Restarting a container does not
reread the file. A failed replacement may restore the previous environment; check
the correlated result before retrying removal.

Do not delete an unresolved undo record manually: recovery and first boot restore
its exact previous files before further mutation. Before upgrading an older host,
finish recovery with its installed helper; the new helper uses the current undo
schema. The upgrade must preserve existing verified domains and the canonical
App address. Local certificate evidence does not establish public ACME issuance;
see the [roadmap](roadmap.md) for image, provider and sustained-operation acceptance.

## Diagnose an operation

Lifecycle HTTP actions return a request id. The host's shared result projection
reports that id with ok, refused or failed and a detail. The admin correlates
the two.

Upload deployments use private per-ID results under
`/var/lib/ajo-ops/deploy/results` and operator journals under
`/var/lib/ajo-ops/deploy/journals`. Their states are running, succeeded, failed,
refused or interrupted. Only operations-capable Apps mount the result directory,
read-only; ordinary Apps cannot read it. The API exposes bounded status fields,
without raw host output or private preview links. An absent receipt remains
unconfirmed; it is not evidence of failure, success or permission to delete the
source. Journal corruption or uncertain storage durability stops further work.

Useful host state is under /var/lib/ajo-state. Inspect the relevant projection,
App logs and host service state. Do not infer execution success from an accepted
HTTP request or from a container merely existing.

The [admin guide](../packages/admin/README.md) maps its screens to their data.
[src/measure.sh](../src/measure.sh) also provides a bounded, read-only host
measurement. Its schema is versioned; consult --help and the source for fields
and interpretation rather than treating summed RSS as committed memory.

## Apply security fixes

The admin sends update with the literal host target. The helper reads a ready
security projection, resolves its origins to installed subpackages and asks APK
for at least the highest required version in one transaction. It uses HTTPS
repositories from the host's Alpine branch and its trusted signing keys.

It preserves unrelated pins, verifies installed versions and refreshes the
security projection. A missing repository version, invalid signature, failed
refresh or remaining finding is a failure. The security database can announce
a fixed version before the mirror publishes it.

The control reports progress, errors, completion and an unconfirmed timeout;
it does not retry automatically. Follow reboot advice, including when packages
were installed but a later verification failed. A live update does not rewrite
the image's reviewed inputs.lock.

## Backup and recovery

There are three distinct facilities:

- The admin's sealed /backup artifact exports and verifies its accounts database.
- backup-apps and app-restore provide local App-data archives and restoration.
- The separate [backup package](../packages/backup/README.md) captures encrypted
  SQLite units and verifies uploads to a configured remote destination.

For the admin artifact, run the engine inside its container:

~~~sh
podman exec admin /bin/ajo-engine /backup export /ajo/data/accounts-copy.sqlite
podman exec admin /bin/ajo-engine /backup verify /ajo/data/accounts-copy.sqlite
~~~

Transfer the copy over authenticated SSH and verify the off-host copy as well.
Use a separate data directory for a restore drill; do not overwrite the live
database merely to test a backup. Preserve the App's origin and secret
configuration needed to interpret restored credentials.

A container version rollback does not roll back database migrations or App
data. A local archive does not protect against host loss, and a successful
remote upload does not prove that restoration works.

## Retire a test deployment

The operator tooling requires doctl; Cloudflare operations also require curl
and jq. Network/authentication errors are failures, not proof that a resource
is absent.

[canary/cleanup.sh](../canary/cleanup.sh) consumes a receipt containing exact
resource IDs. Review that receipt and the protected inventory first. Remove
DNS before releasing its address, then verify absence through successful
provider queries. Keep a record of partial failures and retry only those
recorded resources.

[canary/verify.sh](../canary/verify.sh) is an independent account check. Provider
credentials, resource IDs and live receipts belong in private operator state,
not public documentation.
