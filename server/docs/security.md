# Security model

ajo-server is a single-host deployment system operated by a trusted owner.
Rootless containers and resource limits reduce exposure; they are not a
guarantee for arbitrary hostile multi-tenant workloads.

## Trust and privileges

| Actor or artifact | Authority |
| --- | --- |
| Host owner / ajo-ops | Root-equivalent administration through passwordless doas |
| Ordinary App | Its own data, declared engine capabilities and mounted projections |
| Admin | Platform projections, its accounts database and the optional typed operations FIFO |
| Backup coordinator | All App databases plus a private spool/signing directory |
| HostImage inputs | Reviewed release/APK trust roots, exact versions and hashes |

The admin is rootless but platform-privileged. A compromised admin is not
equivalent to a compromised ordinary tenant. The coordinator stays separate
because its database and signing-key access should not accompany the HTTP UI.

Containers share the operator's rootless mapping. Bind mounts and file
ownership are therefore part of the isolation contract; do not assume different
container names imply different host identities.

## Admin credentials and App visibility

Deployment tokens name one exact `app:<base>` subject. The requested target's
environment maps to its App base; a stored token scope is never broadened by
normalizing it. Authorization requires the same permission in the token and in
the account's current global or team grants. Changes to membership, claims or
role permissions take effect on subsequent requests.

The admin's token management is browser-session-only. It fixes the owner to the
current account and the new credential to `apps:deploy`; a bearer cannot create,
list or revoke credentials through that screen. Revocation uses the complete
stored token ID and checks its owner. Identity alone is not an authorization or
resource filter.

Bearers authenticate only the `/api` upload and deploy routes. Page routes and
their actions read the session cookie alone and ignore a Bearer header. The
global Host payload (boot record, panel process and host metrics) and host
operations require the global `apps:operate` grant; a team developer's Host
screen carries only their Apps, their incidents and the public name their URLs
use. Teams cannot claim the host's own names (admin, host, ops, backup, bkp),
and lifecycle operations on those Apps require global authority even under an
existing claim. A deploy permission does not grant lifecycle, configuration,
people or restore powers.
Generated certificate rows and incidents map through the validated host suffix;
the host's own certificate has no App owner. A custom certificate or incident
requires an active registry row whose domain and visible App match exactly.
Pending registrations, prefixes and guessed suffixes grant no certificate access.

Domain and App secret configuration require an Owner browser session with
global `config:manage` and CSRF protection. Like every page route, they ignore
Bearer credentials; `apps:deploy` grants neither. Authorized loaders read only
the selected, tuple-bound private receipt; TXT challenges never enter shared
projections or App-scoped payloads. The host retains registry/TLS authority and
checks the operator env-file and running container origin. Secret values are
absent from loader data, receipts, URLs, logs, the admin database and
projections; password fields are cleared before dispatch is awaited. The Owner
may store secrets for a production App no container runs yet, never for a
reserved name or an environment. Whoever holds deploy permission for that name,
including a token for it, deploys code that receives them, as for an App
already running: permission to deploy an App is access to its secrets.

The bearer upload receiver requires a canonical App scope even for an Owner.
Each upload is bound to its originating account and token, and PUT refreshes
authentication and current permission after awaiting its bounded body. A
separate token for the same account cannot inspect, append to or cancel that
upload. The receiver bounds reservations, retention, concurrent readers and a
free-space reserve; its [upload contract](../../packages/admin/README.md#upload-receiver)
owns the numbers. Chunks are exclusive, private and synchronized before their
offsets commit. Deletion does not release a reservation until file cleanup
succeeds, account or token deletion cannot cascade away file ownership
metadata, and unknown spool entries fail closed and are preserved.

The CLI reads an App-scoped credential from a bounded private file. The OCI
archive it writes takes files only from `dist/ajo` and the installed engine
package, so no other project file or credential enters the image. It sends the
credential only in the Authorization header to the chosen HTTPS origin,
verifies TLS and refuses redirects. Once deployment submission is attempted, an
unconfirmed result preserves its upload and recovery ID. Only a validated
terminal receipt permits source cleanup or a success report.

Submission refuses protected targets and full receipt quotas before it reads the
source, verifies the stored upload's SHA-256 and freezes its target, length,
digest and deadline in a durable intent before writing a closed typed FIFO
request. Explicit retries require the same originating credential and current
App grant, with authentication reloaded immediately before dispatch. Submitted
and running intents pin their source until a valid terminal host result is
persisted; account or credential deletion does not erase an unresolved intent.

The host copies only fixed, generated chunk paths through the rootless mapping
and checks their ownership, type, length and complete digest; an SSH archive
takes the same path. Either way the host accepts one linux/amd64 image running
as 1000:1000 and exports it with only the requested target/version reference
into the shared store. Import never runs the image entrypoint. Normalization and
shared loading run inside a root-owned cgroup with a private quota-bound
workspace, and the supervisor drains the cgroup before cleanup or further work.

App-scoped deployment cannot replace admin, the host-port App or an App holding
operations/backup mounts. The operator's trusted SSH path retains its platform
capabilities; both paths use the same image checks, journal, replacement and
readiness logic. A capability applies only to the image it was asserted for:
rollback relaunches the previous image with the operations capability its own
container held, stored-version activation refuses an App holding operations
or backup mounts, and no deployment path asserts the backup capability. Request
receipts stay outside shared App projections: only the operations mount reads
their one read-only leaf, never the journals, snapshots or private
configuration beside it.

## Build and boot invariants

The build authenticates inputs, disables network access during assembly,
snapshots the source it consumes and rejects an unsafe root. No reusable SSH
host key, machine identity, owner key or unlocked root password belongs in an
image. The admin archive is prepared outside the builder, with network access
and without dependency install scripts; the builder takes it only for the
commit it builds and installs it only if it matches the SHA-256 recorded when
it was prepared. The archive holds no secret: APP_SECRET is generated on the
host at its first deployment.

At boot the admin is installed only on a host whose first boot reported ready,
so after the metadata route is sealed, through the operator's SSH deployment
path with the operations capability.

Boot reads only the allowed metadata leaves: the host name, the owner keys and
the optional user-data. User-data is data and never runs: it names an ACME
directory and the root that authenticates it, both public, and a leaf in any
other shape keeps access closed. Whoever writes the metadata already chooses the
host's name and owner, so choosing its authority widens nothing. Only
acme-client is given that root, and with it acme-client trusts no other root;
nginx, Apps and the system store never trust it. No secret travels in user-data:
a provider may serve it to the guest over plain HTTP. The host key fingerprints
are served on the host name over HTTPS, so a client that trusts the host's
certificate can check the host key before its first SSH connection. Host access
remains closed after a required failure. Host identity persists across reboots;
cloning an already booted disk can duplicate identities and is not a safe
provisioning shortcut.

The source snapshot and [build tests](../tests/build.test.sh) are part of the
trust contract. A refactor that adds an input must authenticate and snapshot it.

## App isolation

The launcher establishes cgroup limits before App entrypoint execution.
Tenant Apps also share the memory ceiling of their `/ajo` parent, so an
overcommit is killed among them; the admin's parent, `/ajo-admin`, stays
outside it. The 384 MiB host reserve (`AJO_HOST_MEMORY_RESERVE`) lets deploys
and backups run beside tenants at the ceiling. It is sized from peaks measured
outside `/ajo` on a 1 GB host with every App at the ceiling: about 233 MiB of
host use, the admin's steady 34.4 MiB included, plus the admin's growth to its
62.6 MiB peak (28.2 MiB), plus the larger of an import (85.9 MiB peak) and a
backup (its 64 MiB limit), which the deployment lock never runs together.
That is 347.1 MiB, rounded up to 384, which would also hold an import
and a backup at once beside the admin's steady use (382.9 MiB). With 20
starter Apps at this ceiling, a replacement deploy and a backup caused no OOM
kill outside `/ajo`. Host processes that outgrow the
reserve, such as an admin loaded past its measured peak toward its 256 MiB
limit, still meet the global OOM killer. Root gives the admin's launcher an OOM
score of -900 (`AJO_ADMIN_OOM_SCORE_ADJ`), which podman and the admin engine
inherit and the operator cannot lower, so that killer takes the admin last.
Inside `/ajo` root orders the victims the same way. A tenant's launcher gets
the highest score (`AJO_LAUNCH_OOM_SCORE_ADJ`), which podman, conmon, pasta
and the new engine inherit, so a launch at the ceiling is killed before any
running App. Once the launch verifies, root lowers the engine and the App's
conmon to 0 and its pasta to -500, and every sweep sets them again. conmon
keeps the App's score because the restart policy relaunches an engine that
exits from under it: conmon starts the relaunch at the launch's score, but the
floor it inherits, the lowest score a process may set itself, is conmon's, so
a killed engine comes back no more protected than another App's. A killed pasta
leaves the App running without its loopback port. Root writes each score only
to a process still in the cgroup it was found in, and a PID that left it by
the write, which another process may have taken, gets back the score it had,
and the App is restarted as one that lost its network helper. The sweep finds
the pasta as the process of the App's launcher cgroup that holds the
container's network namespace open, and restarts an App without one as a
lifecycle restart does, under the deployment lock, publishing
`network_helper_lost`. That restart is a launch too: at the ceiling it can be
the victim, which leaves the App stopped. A pasta that a killed launch leaves
behind keeps the launch score, so the killer takes it before any running App,
but after a launch's larger processes. The sweep recomputes the ceiling from
MemTotal every minute, so a MemTotal that changes
at runtime (a memory balloon that adjusts managed pages, or hotplug) stops
every tenant App. If it grew, none relaunches until the next boot, because the
ceiling is never loosened at runtime. The admin never depends on the ceiling:
it keeps running and relaunching.
The containment sweep verifies that state; it is not the mechanism that first
places a new process inside its limits. Storage quotas and reserve checks
protect distinct resources and must not be treated as interchangeable.

Apps listen behind loopback ingress. The host manages names and TLS, and rejects
unknown hostnames. Port 80 serves ACME challenges for every name and redirects
a name to HTTPS once its TLS block exists; before that, the App answers over
plain HTTP. Never replace the launcher with an ad-hoc podman command
that omits its containment, mounts or environment policy.

## Operations and secrets

Operations use a closed protocol, bounded execution and one receipt per request
ID, bound to its request by name, kind, ID and target. Receipts carry no
environment names or values and no App output: a failed candidate's log lines
reach only the operator's SSH stream, reduced to printable ASCII so they cannot
drive the operator's terminal. So does a refused deployment's list of the
required environment names it lacks, which never carries values. The importer
reads those names from the image's descriptor inside its boundary and follows
no link in the image.
Global host operations require global authorization; a team owning an App
named host must not gain authority over the host.

Keep App secrets in host-owned environment files. A deployment writes a
random APP_SECRET there when the App has none, as the operator, from
/dev/urandom, into its mode-0600 file; the value never enters an argument,
journal, receipt or projection. Keep backup keys and OAuth
material under the private backup mount. Shared projections must contain
status, not credentials, private keys, device-flow codes or bootstrap invites.

Package signatures and HTTPS verification remain enabled during security
updates. A failed or unverified update must not be reported as success.

## Verification and reporting limits

[Development](development.md) maps changes to their verification requirements.
The security update suite exercises real APK signatures and transactions in
isolated fixture roots. Image boot tests use QEMU. Backup transport fixtures do
not prove behavior of a real Google account after host loss or prolonged use.

Do not publish secrets or exploit details in a public issue. The repository
does not currently advertise a dedicated security-reporting address or a
production support commitment.

The [roadmap](roadmap.md#planned-work) distinguishes implemented
mechanisms from product evidence that remains open. Local tests do not close
those operational requirements.
