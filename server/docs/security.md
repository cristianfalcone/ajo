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

Domain configuration requires a browser session with global `config:manage`
and CSRF protection. Like every page route, it ignores Bearer credentials;
`apps:deploy` grants no domain configuration authority. Authorized loaders read
only the selected, tuple-bound private receipt; TXT challenges never enter shared
projections or App-scoped payloads. The host retains registry/TLS authority and
checks the operator env-file and running container origin. The admin neither
reads nor changes environment values.

The credential contract is integrated through published packages. The bearer
upload receiver requires a canonical App scope even for an Owner. Each upload
is bound to its originating account and token, and PUT refreshes authentication
and current permission after awaiting its bounded body. A separate token for
the same account cannot inspect, append to or cancel that upload.

The receiver reserves the declared size, bounds per-account/global retention
and concurrent readers, and keeps a free-space reserve. Exclusive private
chunks are synchronized before their offsets commit. Recovery reconciles
metadata with stored files; deletion does not release its reservation until
file cleanup succeeds. Account/token deletion cannot cascade away file ownership
metadata. Unknown spool entries fail closed and are preserved. Expiry is checked
on requests; cleanup is not a scheduled deadline. See the
[upload contract](../packages/admin/README.md#upload-receiver) for exact limits.

The CLI reads an App-scoped credential from a bounded private file outside its
Podman build context. It sends it only in the Authorization header to the chosen
HTTPS origin, verifies TLS and refuses redirects. An ambiguous reservation is
not recreated automatically. Once deployment submission is attempted, an
unconfirmed result preserves its upload and recovery ID; `--resume` observes the
same receipt without submitting host work. Only a validated terminal receipt
permits source cleanup or a success report.

Submission refuses protected targets and full receipt quotas before it reads the source, then verifies the stored upload's SHA-256; a verified upload still requires OCI validation and deployment.
Submission freezes its target, length, digest and deadline in a durable intent
before writing a closed typed FIFO request. The same originating credential and
current App grant are required on explicit retries, with authentication reloaded
immediately before dispatch. Submitted and running intents pin their source;
maintenance releases that pin only after persisting a valid terminal host result.
Account or credential deletion does not erase an unresolved intent.

The host copies only fixed, generated chunk paths through the rootless mapping,
checks their ownership, type, length and complete digest, then loads them in an
isolated image store. An SSH archive takes the same path after the same 128 MiB
bound. Either way the host accepts one linux/amd64 image running as 1000:1000
and exports that immutable image with only the requested target/version reference.
Only that normalized archive enters the shared store. Import never runs the
image entrypoint. Normalization and shared loading execute inside a root-owned
cgroup capped at 256 MiB, half a CPU and 128 processes; their private workspace
has a 512 MiB / 16,384-inode project quota. The external supervisor drains the
cgroup before cleanup or further work.

App-scoped deployment cannot replace admin, the host-port App or an App holding
operations/backup mounts. The operator's trusted SSH path retains its platform
capabilities. Both paths use the same image checks, journal, replacement and
readiness logic.
A capability applies only to the image it was asserted for: rollback relaunches
the previous image with the operations capability its own container held, and
stored-version activation refuses an App holding operations or backup mounts.
The backup capability is not asserted or restored by this path.
Request receipts stay outside shared App projections: only the operations
mount reads their one read-only leaf, never the journals, snapshots or private
configuration beside it. The
[roadmap](roadmap.md#deployment-for-external-developers) records local integrated
deployment acceptance and the remaining deployed consumer verification.

## Build and boot invariants

The build authenticates inputs, disables network access during assembly,
snapshots the source it consumes and rejects an unsafe root. No reusable SSH
host key, machine identity, owner key or unlocked root password belongs in an
image.

Boot reads only the allowed metadata leaves. Host access remains closed after
a required failure. Host identity persists across reboots; cloning an already
booted disk can duplicate identities and is not a safe provisioning shortcut.

The source snapshot and [build tests](../tests/build.test.sh) are part of the
trust contract. A refactor that adds an input must authenticate and snapshot it.

## App isolation

The launcher establishes cgroup limits before App entrypoint execution.
The containment sweep verifies that state; it is not the mechanism that first
places a new process inside its limits. Storage quotas and reserve checks
protect distinct resources and must not be treated as interchangeable.

Apps listen behind loopback ingress. The host manages names and TLS, and rejects
unknown hostnames. Never replace the launcher with an ad-hoc podman command
that omits its containment, mounts or environment policy.

## Operations and secrets

Operations use a closed protocol, bounded execution and one receipt per request
ID, bound to its request by name, kind, ID and target. Receipts carry no
environment names or values.
Global host operations require global authorization; a team owning an App
named host must not gain authority over the host.

Keep App secrets in host-owned environment files. Keep backup keys and OAuth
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


## App secret non-disclosure

App configuration requires Owner `config:manage`, a browser session, and CSRF. Bearer credentials never authenticate it. Secret values are absent from loader data, receipts, URLs, logs, the admin database, and projections; password fields are cleared before awaiting dispatch.
