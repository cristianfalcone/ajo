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

Create the corresponding DNS A record. Provider provisioning and DNS are manual;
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
launching it, the operator must provide a root-owned mode-0600 environment file
at /var/lib/ajo-env/admin.env with the host-specific APP_URL and APP_SECRET.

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

Mail is configured separately in Configuration. An unconfigured channel means
alerts cannot leave the host; it does not disable on-screen incidents.

## Deploy other Apps

Install the [deployment plugin](../packages/ajo-kit-server/README.md) in the App:

~~~sh
kit deploy ajo-ops@panel.example.com --key /path/to/ssh-key
~~~

The git branch selects production, staging or a preview. Deployment loads the
OCI archive, assigns a named version and checks HTTP readiness. Replacement
records the prior image before stopping it; a failed replacement attempts to
restore that image. This is App rollback, not host replacement.

Avoid editing container flags independently. app-launch and app-resume own
containment, mounts, environment and lifecycle. The port registry owns routing
ports; the admin normally claims the host-name port first.

## Diagnose an operation

The HTTP action returns a request id. The host's result projection reports the
same id with ok, refused or failed and a detail. The admin correlates the two.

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
