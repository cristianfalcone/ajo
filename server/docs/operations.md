# Operations

Host provisioning and App deployment are separate operations. Review
[Security](security.md) before granting an App platform capabilities.

## Build and provision a host

Prepare the admin archive from the commit to build, on a Linux x64 machine with
Git, Node and pnpm ([Development](development.md#the-admin-archive)):

~~~sh
./src/admin.sh
~~~

Keep its `ajo-admin-<commit>` directory in the directory the image is built in.
Then, on a prepared disposable Alpine builder with a verified input cache:

~~~sh
doas ./src/build.sh
./tests/smoke.sh <release-directory>
~~~

The build writes one release directory named by its release tag,
`hostimage-<build identity prefix>`: image.raw.bz2 (a bzip2-compressed raw GPT
disk), admin.oci, manifest.tsv, inputs.lock and checksums.sha256. The manifest
names the tag, the host-operation contract the image provides
(`host_contract`) and the one its admin requires (`admin_contract`).
checksums.sha256 names each asset `<tag>/<asset>`, so check it from the
directory's parent: `sha256sum -c <tag>/checksums.sha256`. A booted host
records its tag and contract in `/usr/local/share/ajo/release.tsv`, which the
Owner reads over SSH.

Import the image as a DigitalOcean custom image and create a Droplet with:

- the desired fully qualified host name;
- the owner's SSH public key;
- a region and size suitable for the workload.

Create DNS A records for the host and `*.<host>`, both pointing to its public IP.
For `panel.example.com`, this means `panel.example.com` and
`*.panel.example.com`. Every deployed App then gets `<app>.panel.example.com`,
and nginx creates its exact route at deployment. Unknown names remain unavailable.

The host requests each name's certificate when the name appears: its own name
within a minute of resolving to the host, with no SSH step, and an App's name
at the end of its deployment. A name without a certificate is requested only
once a random file under `/.well-known/acme-challenge/` fetched by that name
returns the separate random value the host wrote in it, so a missing DNS
record costs no failed authorization. renew-cert also runs every 15 minutes
from `/etc/periodic/15min`: acme-client renews inside its window, and a failed
name retries with a backoff
that doubles from 15 minutes to a day. A deployment or a domain check requests
its name at once until the name has failed four times; then it waits out the
backoff as well, because after five failed authorizations in an hour Let's
Encrypt refuses new orders for that name. Each acme-client run is bounded: after
90 seconds all of its processes are stopped and the name reports `acme_timeout`.
Its output and acme-client's go to syslog. The certs projection reports each
name, `name_unreachable` while DNS does not point at the host, which the admin
shows as waiting for DNS rather than as a failing renewal. Once a name is
served over HTTPS, port 80 redirects it there with 308; ACME challenges are
never redirected, and a name without a certificate keeps serving over HTTP.
`kit host create` makes a local host, in QEMU on the developer's machine, or a
DigitalOcean one through doctl
([deployment plugin](../../packages/ajo-kit-server/README.md#hosts)); DNS records
stay manual, and other providers are provisioned by hand. Image import
interfaces differ: decompress the raw image when an upload interface does not
accept bzip2.

Before the first SSH connection, verify the host-key fingerprint through the
provider console or another trusted channel: once the host serves its name over
HTTPS, `https://<host name>/.well-known/ajo/host-keys` lists it. A key obtained
with ssh-keyscan is a candidate, not independent proof of identity. Add only
the verified key to known_hosts; deployment does not accept an unknown key for
you.

A required first-boot failure keeps access closed. Inspect console output and
the boot result before retrying. Do not bypass the access gate.

### Sign and publish a release

[release.sh](../src/release.sh) signs checksums.sha256 with one
`ssh-keygen -Y sign` in the `ajo-release` namespace, writing
checksums.sha256.sig, and verifies it at once against the key
[allowed_signers](../../packages/ajo-kit-server/allowed_signers) pins for the
principal `release@ajo.dev`. The key is a private key file, or a public key
whose private half ssh-agent holds; it never enters the repository or the
builder. Signing refuses a release whose checksums do not match or that is
already signed, and removes a signature the pinned key does not verify.

Clients order releases by the `source_date_epoch` in their signed manifests
(the source commit's time), and git does not make that time grow with
publication. So sign takes the manifest.tsv of the latest published release
(`first` for the repository's first release) and refuses a release whose
`source_date_epoch` is not strictly later; a release built from an older commit
is published only after a new commit on top of it.

~~~sh
gh release download <previous-tag> --pattern manifest.tsv --repo <repository> --dir <previous>
./src/release.sh sign <release-directory> <signing-key> <previous>/manifest.tsv
./src/release.sh verify <release-directory>
~~~

Both check that checksums.sha256 names exactly this directory's assets under
its tag and that manifest.tsv names the same release; verify then checks the
signature, then every checksum. Publishing is a manual step: sign prints the
`gh release create` command that uploads the six files as a release named by
the tag to the public artifacts repository, which holds only artifacts and
their README. The repository needs one commit (the README) for gh to create
the tag, and immutable releases enabled so published assets and tags cannot
change: `kit host create --provider digitalocean` hands DigitalOcean the
release's URL and refuses a release GitHub does not report as immutable. Each
asset is then at `releases/download/<tag>/<asset>`, the path checksums.sha256
names after the tag.

The artifacts repository is
[cristianfalcone/ajo-releases](https://github.com/cristianfalcone/ajo-releases):
`repository` in release.sh, which sign prints in the upload command, and
`releases` in ajo-kit-server's
[release.ts](../../packages/ajo-kit-server/src/host/release.ts). allowed_signers
pins one release key, the ED25519 key
`SHA256:66Kv60q4nkc00nX7PwgLPerqCzcIlfnOcIRBQVPhGU8`; sign, verify and
`kit host create` accept a signature by no other key.

Each ajo-kit-server release pins the oldest HostImage release a new host boots:
`oldest` in release.ts, the `source_date_epoch` of the latest release when the
package is published, read from that release's signed manifest.tsv. It pins
the first public release, hostimage-ca271629ea6971ac (1790737978). Raise it
before publishing a package after a newer release, so a latest pointer moved
back to an older signed release is refused.

## The shipped admin

The image carries the admin archive it was built with. On every boot that first
boot reports ready, local.d deploys it after the recorded Apps resume and
interrupted deployments are recovered, while the host has never had an admin:
through the SSH deployment path, as ajo-ops, with the operations capability.
The console then prints `admin=https://<host name>` after first boot's result
line, on this boot and on every later one that finds the admin. An existing
admin container, running or stopped, is kept, including one a recovered
rollback restores. A boot cut off before or during the install leaves nothing
the next boot needs: the deployment journal recovers an interrupted attempt and
the next boot installs again. The install needs the host's import storage
reserve, which an unresized 2 GiB image root does not have.

Once the host has had an admin, the boot never installs the image's again: that
archive may be older than an admin you deployed over SSH, and the admin's data
may already be migrated past it. If the admin container is later gone
(removed, or left absent by a failed replacement), each boot prints
`[ajo] [error] admin-install: no admin container; redeploy it over SSH` to the
console. Deploy the admin you want as
[Configure the admin](#configure-the-admin) shows.

Other Apps are packaged by kit deploy, as the
[deployment plugin](../../packages/ajo-kit-server/README.md#the-app-image)
describes.

## Configure the admin

The admin OCI declares NODE_ENV=production and AJO_DATA=/ajo/data, and the
host supplies the rest: launch sets APP_URL to the host's public HTTPS origin,
`https://<host name>`, and the deployment writes APP_SECRET, as for every App
(see [Deploy other Apps](#deploy-other-apps)). Do not put credentials in an OCI
image, repository, command transcript or public state projection.

To replace the admin, run `pnpm kit host update` in a project whose
`kit.host` is the host, on a machine that records its SSH access, as
`kit host create` does
([ajo-kit-server](../../packages/ajo-kit-server/README.md#updating-the-admin)). It
installs the latest release's admin only when that release is newer than the
installed admin's and its `admin_contract` equals the `host_contract` in the
host's `/usr/local/share/ajo/release.tsv`, and records the release it installed
in `/var/lib/ajo-ops/deploy/admin-release`. An admin for another contract goes
only on a new host ([Upgrading an existing host](#upgrading-an-existing-host)).
The boot's install records the image ID of the admin it deployed in
`/var/lib/ajo-ops/deploy/admin-installed`, which kit host update takes as the
image's release. By hand, deploy a release's admin.oci over SSH with the
operations capability; nothing then checks the pairing. Then record its
release, as ajo-ops on the host, or kit host update stops with
`admin_unrecorded` rather than guess which admin runs:

~~~sh
sh packages/ajo-kit-server/deploy.sh <tag>/admin.oci /path/to/ssh-key ajo-ops@panel.example.com admin --ops
ssh -i /path/to/ssh-key ajo-ops@panel.example.com \
  "printf 'admin_release\t%s\nadmin_image\t%s\n' <tag> \"\$(podman container inspect --format '{{.Image}}' admin)\" > /var/lib/ajo-ops/deploy/admin-release"
~~~

The SSH helper owns the --ops option; the generic kit deploy CLI does not
expose it. Only trusted platform applications should receive that capability.

At startup the admin applies migrations. If no account or live invitation
exists, its log contains a single-use /claim/... URL. Read it over authenticated
SSH, open it on the public HTTPS origin and register a passkey. Do not retain
the invitation token in documentation or logs outside the host.

Admin passkeys require user verification, a PIN or biometric in every ceremony.
If no Owner can sign in with such a passkey, for example after every Owner's
passkey was lost, reset the admin's accounts as ajo-ops over SSH. Under the
deployment lock, stop the admin, move its database aside within its data leaf
(it is kept, not deleted) and resume it. The
bootstrap then logs a fresh claim URL, and the block prints the first one
logged after the resume. It pauses a second after the stop, so no line from an
earlier start shares the second its log filter begins at. It assumes the
admin's environment file, /var/lib/ajo-env/admin.env, sets no DATABASE_PATH,
so the database is database.sqlite in the data leaf:

~~~sh
sh -ec '
exec 9> /var/lib/ajo-ops/deploy/lock
flock 9
podman stop admin >/dev/null 9>&-
sleep 1
aside=/var/lib/ajo-data/admin/accounts-$(date -u +%Y%m%dT%H%M%SZ)
podman unshare sh -ec "mkdir $aside && mv /var/lib/ajo-data/admin/database.sqlite* $aside/" 9>&-
since=$(date -u +%Y-%m-%dT%H:%M:%SZ)
/usr/local/libexec/ajo/app-launch --resume admin 9>&-
exec 9>&-
tries=0
until podman logs --since "$since" admin 2>&1 | grep ajo_admin_bootstrap_invite; do
	tries=$((tries + 1))
	[ "$tries" -lt 60 ] || exit 1
	sleep 1
done
'
~~~

If the block stops with an error before the resume, the admin stays stopped:
start it again with `/usr/local/libexec/ajo/app-launch --resume admin`. If no
claim URL appears within a minute, `podman logs admin` shows why.

The reset starts from an empty database: people, teams and API tokens are
created again, and upload and deployment records stay in the moved database.

The relying-party id and accepted origin normally derive from the host
projection. AJO_RP_ID and AJO_ORIGINS are explicit overrides for controlled
development or recovery. Credentials registered for localhost do not become
credentials for a public domain.

Mail is configured separately in Server settings. An unconfigured channel means
alerts cannot leave the host; it does not disable on-screen incidents.

## Deploy other Apps

Apps deploy with the [deployment plugin](../../packages/ajo-kit-server/README.md),
by App-scoped token over HTTPS or by the operator's SSH key; its README owns the
commands, credentials and branch targets. Both transports pass one archive to
the host's deployment supervisor. The supervisor journals its identity and
previous image before replacement, assigns a named version and checks HTTP
readiness. A success reports the App's URL, its generated address
`https://<app>.<host>` (`https://<host>` for the admin): the `url` field of a
token receipt, and an `app-deploy: url` line before the outcome over SSH. It
also reports the name's HTTPS state, `ready` or `pending <reason>` with the
reason from the name's certificate row, or `pending renewal_interrupted` when
the deployment was interrupted before the request answered: the `https`
receipt field and an `app-deploy: https` line. A pending certificate never
fails a deployment; the App answers over HTTP until the periodic run obtains
it. A
failed replacement attempts to restore the previous image and the
last environment revision proven to run with it. Before the rollback, an SSH
deployment prints the candidate's first engine error (`app-deploy: cause`) and
its last 20 log lines (`app-deploy: log`), as printable ASCII; token receipts
carry only the detail code and never App output. The supervisor's helpers
(Podman's image and container lines, the certificate request) write to syslog
under the `app-deploy` tag, never to either caller (when syslog refuses them,
an SSH caller sees an `[ajo] [warning]` line instead); over SSH, only a
preview's new link (`preview-link:`) joins the supervisor's own lines. After a
confirmed rollback, correct or reapply the desired environment edit and submit
a new deployment.
Container rollback preserves the current App data and migrations.

An `APP_URL` in the App's environment file must be exactly one of the origins
the host serves for it: the generated address or a verified custom domain,
without a path or trailing slash. Any other value is refused before replacement
with `app_url_not_served`; remove it or verify the domain first. Without
`APP_URL`, launch uses the generated address.

When the App's environment file, `/var/lib/ajo-env/<app>.env` (mode 0600,
owned by ajo-ops), has no `APP_SECRET`, the deployment writes a random one
there (32 bytes as hexadecimal) when it replaces the App, creating the file if
needed. A deployment that stops earlier leaves the file as it was, a rollback
removes the line with the rest of the candidate configuration, and later
deployments keep it. Replace it through Secrets or over SSH; replacing it can
invalidate prior signed links and proofs.

A deployment reads the environment names the image's sealed descriptor
(`/app/manifest.json`) requires. The image configuration supplies the names it
sets to a non-empty value (a kit image sets `NODE_ENV`) unless the environment
file lists them, since its line replaces the image's value, and launch supplies
`APP_URL` and `AJO_ORIGINS_FILE`; every other required name needs a non-empty
value in the environment file, including the generated `APP_SECRET`. Otherwise
the deployment is refused with `env_missing` before the image is loaded or
anything replaced, and SSH prints the absent names, never values, as an
`app-deploy: missing` line before the outcome; a token receipt carries only
the code. Set them through [Secrets](#change-app-secrets), which accepts them
before the first deployment, then deploy again. Secrets takes only names of at
most 64 characters that start with a letter, other than `APP_URL`, `NODE_ENV`,
`HOST`, `PORT`, `TRUST_PROXY`, `DATABASE_PATH` and those starting with `AJO_`;
a required name outside that set goes in the environment file over SSH. An
image without a descriptor requires none.

Every launch labels its container with the configuration revision it runs. The
host refuses to replace or reconfigure a container without that label, and it
understands only the current deployment journal format: an older, unreadable or
inconsistent journal stops further work. Do not edit deployment journals by hand.

Starting or restarting resumes the App's prepared launcher; neither checks
custom domains, because Host admission belongs to the runtime. Activating a
stored version of an App, running or stopped, is a journaled deployment: it
first settles pending domain work, replaces the container only after the
replacing checkpoint, passes the same readiness and configuration checks as a
deployment, records the applied revision, and a failure restores the previous
immutable image with that container's own operations capability. The host
refuses to activate an App that holds the operations or backup capability;
deploy an operations App over SSH. The backup coordinator is not deployed
through this path. Inspect the correlated result before retrying. Neither
operation rolls back App data or database migrations.

Token deployments go through the admin's
[upload and deployment API](../../packages/admin/README.md#upload-receiver); only
a terminal receipt confirms the host outcome. Pending deployments retain their
source beyond upload expiry. If the host receipt remains unavailable, inspect
the private journal and operations service before retrying or removing
anything. The host reconciles journals when its operations agent starts and
before the next mutation; interrupted candidates are not automatically executed
again. SSH, typed deployment, lifecycle actions and preview retirement share
the deployment lock.

Avoid editing container flags independently. app-launch, with its `--resume`
mode, owns containment, mounts, environment and lifecycle. The port registry
owns routing ports: the host name's port 8080 belongs to the admin alone, and
every other App claims from 8081.

## Change App secrets

Open the App's Secrets settings as Owner, from **Secrets** on the App's page.
**Change** on a name takes its new value in an empty field, **Add secret** takes
a new name and value, and **Remove** removes a name after a confirmation; each
is one submission, and names you do not touch are kept. `APP_URL`
remains the operator-owned canonical address, changed through normal
deployment, not through Secrets or when adding an alias.

An App's secrets can be set before its first deployment: name it under **Not
deployed yet** on the Apps screen, which also lists every App whose secrets the
host keeps without a container. For a name no container runs, the host writes
the environment file without launching or restarting anything, and the first
deployment reads it. Whoever may deploy that name, including with a token for
it, deploys code that receives these values, as for an App already running.

Wait for the result correlated to that submission. A submitted or unconfirmed
result is not completion and must be inspected before retrying. When the host
reports a terminal success, confirm the applied revision and the public list of
names. Values cannot be read back from the admin.

The host records desired and applied revisions around replacement. If an
operation is interrupted, inspect its correlated receipt and journal plus the
current desired/applied state. Recovery preserves a known-ready container or
finishes the new ready container before publishing one applied revision; do not
edit the journal or receipt by hand.

## Custom production domains (host integration)

Every App has a generated address through the host wildcard DNS record. The host
also supports up to eight exact custom names per production App. Open the App's
Domains tab in its settings as Owner. Each alias retains its URL; no canonical
redirect is imposed. Over the trusted operator SSH session, an explicit request
is:

~~~sh
doas /usr/local/libexec/ajo/app-domain request <unique-id> add <app> <domain>
~~~

Read its private receipt at `/var/lib/ajo-ops/results/domain.<unique-id>.json`.
For a pending registration, publish a TXT record named `_ajo.<domain>` with value
`ajo-domain=<challenge>`, using that receipt. Keep the complete value in the first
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
establish activation. `origin_mismatch` means the running container lacks the
configured `APP_URL` or the mounted manifest; redeploy before retrying. Missing
DNS, failed issuance or an unconfirmed reload do not establish success.

Remove a custom address by typing it in the confirmation, or submitting `remove`
with a fresh request ID. Other addresses, data, images and environment values
remain. The host refuses removal of the persisted or running canonical `APP_URL`,
even if the container is stopped or absent. To retire that address, first change
the operator env-file and deploy the replacement. Restarting a container does not
reread the file. A failed replacement may restore the previous environment; check
the correlated result before retrying removal.

Do not delete an unresolved undo record manually: recovery and first boot restore
its exact previous files before further mutation. An older host finishes its own
recovery ([Upgrading an existing host](#upgrading-an-existing-host)). Local
certificate evidence does not establish public ACME issuance;
see the [roadmap](roadmap.md) for image, provider and sustained-operation acceptance.

## Diagnose an operation

Every typed request answers in its own private receipt,
`/var/lib/ajo-ops/results/<kind>.<id>.json`, where kind is ops (lifecycle),
deploy (upload), config (App secrets) or domain. Lifecycle HTTP actions return
the request id; its receipt reports succeeded, refused or failed and a detail.
Lifecycle receipts are kept for an hour and domain receipts for a day, at most
128 of each; deployment and configuration receipts leave with their journal.

Upload deployments also keep operator journals under
`/var/lib/ajo-ops/deploy/journals`. Their states are running, succeeded, failed,
refused or interrupted. Only operations-capable Apps mount the receipts
directory, read-only; ordinary Apps cannot read it. The API exposes bounded status fields,
without raw host output or private preview links. An absent receipt remains
unconfirmed; it is not evidence of failure, success or permission to delete the
source. Journal corruption or uncertain storage durability stops further work.

Useful host state is under /var/lib/ajo-state. Inspect the relevant projection,
App logs and host service state. Do not infer execution success from an accepted
HTTP request or from a container merely existing.

contain-apps verifies every running App each minute. An App whose pasta, the
process that serves its loopback port, is gone while the App still runs (an OOM
kill at the tenant ceiling can take it) is restarted as a lifecycle restart
is: `app-deploy recover`, a stop, then `app-launch --resume`, under the
deployment lock. That run publishes `network_helper_lost` in
`/var/lib/ajo-state/contain/last.tsv`, which the admin shows as a failing
sweep, and syslog keeps the App and the outcome under the `contain-apps` tag.
While a deployment holds the lock, the restart waits for the next minute. At
the ceiling the restart's own launch can be OOM-killed; the App is then
stopped and syslog says it did not restart.

Every deployment, every lifecycle request (start, stop, restart, remove,
activate), host update and sweep restart runs deployment recovery first, so
while recovery fails they all fail: a replacement at the tenant ceiling whose
rollback the OOM killer keeps taking leaves the host there, and the admin
cannot even stop an App to free memory. Free memory under `/ajo` over SSH as
ajo-ops instead. A killed launch leaves its pasta behind in the App's launcher
cgroup, `/sys/fs/cgroup/ajo/<app>/.launcher`, still at the launch's OOM score
of 1000 (a verified App's pasta runs at -500): kill those processes, or stop a
tenant App with `podman stop <app>` while holding the deployment lock, as the
admin reset above does. The next deployment or lifecycle request, or the next
sweep restart, then completes recovery.

The [admin guide](../../packages/admin/README.md) maps its screens to their data.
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

## Upgrading an existing host

A release's admin and guest scripts go together: the admin speaks the
host-operation protocol of the scripts it ships with, and no release upgrades
an older HostImage in place. A host built before release sets has no
`/usr/local/share/ajo/release.tsv`. Such a host is replaced by one built from a
release, not upgraded. Moving App data onto the new host waits for safe host
replacement on the [roadmap](roadmap.md#planned-work); until then the older
host keeps its own image, and the new one starts with only the Apps deployed
to it.

These changes are why an older host's state does not carry over, and what
differs on a new host:

- Every typed request answers in its own JSON receipt
  ([Diagnose an operation](#diagnose-an-operation)), and deployment journals
  are `ajo.deploy.journal/v6`. app-deploy reads no other format: an older
  journal stops it with `invalid deployment journal`. A host retires a journal
  when its recovery next runs, an hour after the deployment finished or a day
  after a secrets change.
- An older host could launch a container with `--unverified`, which left it
  without the configuration revision label. The host refuses to replace or
  reconfigure an unlabeled container, so such an App is deployed again.
- The host no longer probes a running App for the `X-Ajo-Origins` marker, and
  ajo-kit 0.4.0 no longer sends it. On an older host, an App with a verified
  custom domain rebuilt with ajo-kit 0.4.0 fails that probe and its previous
  version is restored; it needs a new host.
- An unresolved domain undo record is finished by the helper that wrote it:
  the current helper reads only its own undo format.
- contain-apps runs every minute and stops, by its full ID, every running
  ajo-ops container whose name is outside the App grammar (other than the
  backup connection ceremony's), reporting `container_name_invalid`. Run no
  containers of your own as ajo-ops.
- backup-apps captures each App under the deployment lock, and app-restore
  holds it from its storage check through the resume, so a backup or restore
  waits for a deployment, lifecycle action or preview retirement and holds the
  next one off.
- The admin writes no backup artifact of its own and raises no backup-age
  alert. backup-apps archives its data leaf like any App's, and the admin
  alerts when that sweep fails or stops running.
- ajo-kit-server 0.2.0 or later and the admin's
  [upload API](../../packages/admin/README.md#upload-receiver) go together:
  ajo-kit-server 0.1.1 cannot deploy to this admin by token, and 0.2.0 or later
  cannot deploy to an older one.
- Receipts that older canary tooling wrote have no session row, and
  [cleanup.sh](../canary/cleanup.sh) and [verify.sh](../canary/verify.sh) refuse
  them. Retire those sessions with the checkout that wrote them.

## Backup and recovery

[Architecture](architecture.md#backup-layers) lists the two backup layers.
backup-apps and app-restore archive and restore every App's data leaf, the
admin's included, without its transient uploads spool.

The bkp coordinator is not packaged or deployed by any host path yet. To
authorize its off-host target, the owner, as ajo-ops over SSH:

1. loads a coordinator image as `localhost/bkp:v<n>` and removes any other
   `localhost/bkp` tag that was not loaded over SSH;
2. writes `/var/lib/ajo-env/bkp.env`, mode 0600, with `AJO_BKP_CLIENT_ID`,
   `AJO_BKP_CLIENT_SECRET` and `AJO_BKP_RECIPIENT`;
3. runs `/usr/local/libexec/ajo/backup-connect localhost/bkp:v<n>`, which uses
   only the local image, shows the device code on this terminal and seals the
   connection under the private backup mount.

`/usr/local/libexec/ajo/backup-kit` prints the offline recovery kit. Send it to
the terminal, a pipe or a private file you own (mode 0600, one link); it refuses
any other redirect, and a recipient that differs from the one the coordinator
uses.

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

[canary/cleanup.sh](../canary/cleanup.sh) consumes a receipt that starts with a
`session` row naming the session tag, followed by exact resource IDs and
pending DNS names. Review that receipt and the protected inventory first.
Cleanup deletes only resources that carry the session's mark, removes DNS
before releasing its address and verifies absence through successful provider
queries. Keep a record of partial failures and retry only those recorded
resources.

[canary/verify.sh](../canary/verify.sh) takes the same receipt and independently
checks the account for anything of that session, and optionally that a
protected inventory survived. Provider credentials, resource IDs and live
receipts belong in private operator state, not public documentation.
