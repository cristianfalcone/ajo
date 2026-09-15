# Roadmap

Reconciled on 2026-09-14. This is the canonical record of product work,
release gaps and deferred directions. [Architecture](architecture.md) describes
what exists; [Operations](operations.md) describes supported commands.

The goal is a small host that another ajo-kit developer can provision, deploy
to and recover confidently. There is no committed calendar or total execution
order. Token deployment has passed local and temporary live-canary acceptance;
the packages are published, and a first human external consumer remains a separate gate. The
dependencies below do not authorize implementation, publication or cloud changes.

## Status

- **Implemented**: the mechanism exists; this is not a production-readiness claim.
- **Partial**: mechanisms exist, but the stated workflow or acceptance evidence is incomplete.
- **Planned**: recorded product work that is not implemented yet.
- **Deferred**: a direction with an activation condition or a decision still needed.

## Implemented baseline

| Capability | Current implementation |
| --- | --- |
| Host foundation | Authenticated offline image builds, first boot, SSH/ingress, TLS issuance, rootless containers and resource limits. See [architecture](architecture.md). |
| App deployment | SSH or App-scoped HTTPS deployment, named versions, readiness, rollback and interrupted-result observation; production, staging and previews derived from branches. See [deployment](../packages/ajo-kit-server/README.md). |
| Administration | Passkeys, invitations, scoped team access, App controls, logs, live projections, mail alerts and security-update feedback. See [admin](../packages/admin/README.md). |
| Backup mechanisms | Account exports, local App archives, encrypted coordinator units, remote readback, generation retention, restore proofs and recovery-kit primitives. See [backup](../packages/backup/README.md). |
| Release mechanisms | Signing, trust generations, key transitions and verification exist in [release tooling](../src/release.sh); durable release identities and distribution are not established. |

Do not reopen staging/previews, basic access control, alerting, the backup
coordinator or retention as unimplemented features. Their remaining product and
operational gaps are narrower than their original design phases.

## Planned work

| Work | Status | Completion evidence |
| --- | --- | --- |
| Deployment for external developers and CI | Partial | Revocable, scoped deployment tokens work end to end without the operator's SSH key; failed uploads/deployments cannot escape scope or report success. See the sequence below. |
| Operational backup and recovery | Partial | A packaged coordinator is deployed with real Apps; a complete host-loss drill verifies data, identities and recovery from the off-host kit. Measure the protection window and restore time. |
| Release for other operators | Partial | Durable signing identity and recovery procedure, distributed verified artifacts, and an independent consumer reproducing the supported install/deploy path. Test keys are not release identities. |
| Host provisioning | Planned | A supported, repeatable path to import an image and provision a host; automate the currently manual provider/DNS steps only within an explicit scope. |
| Safe host replacement | Planned | Restore a candidate host, validate it, switch traffic safely and exercise rollback without losing or duplicating writes. Requires complete recovery evidence first. App image rollback does not roll back data or migrations. |
| Per-App secret management | Planned | Scoped administration and rotation of App secrets, with storage/encryption policy defined and no secret values in shared projections or logs. Operator-owned environment files and mail configuration already exist. |
| Custom App domains | Planned | Manage names outside the host's generated App subdomains, including ownership checks, routing, TLS and removal. Generated environment URLs already exist. |
| Unattended operation and degraded recovery | Partial | Observe a successful automatic TLS renewal on an authorized long-lived host; exercise recovery with a degraded host and console-only/no-network conditions. Initial issuance and local failure tests do not close these cases. |

### Deployment for external developers

The credential stage is implemented: `/tokens` manages the caller's own App-scoped
credentials, `apps:deploy` is distinct from lifecycle powers, and scope checks
use current account/team grants. A token covers one App base and all of its
environments, expires after 90 days, and can be revoked by its owner. The
creation response is the only plaintext disclosure.

The admin pins published core 0.2.0, auth 0.5.0 and mail 0.2.0 with verified
registry integrities. Verification of the preceding credential stage covered admin
typechecking, tests and its rebuilt App graph; browser checks covered credential management.
Engine/host and live-consumer acceptance are recorded separately below.
The temporary packaged development host also needs a follow-up on stylesheet
injection: its served client omitted CSS, while the production App build emitted
a stylesheet and passed that stage's bundle contract. The current graph is measured separately below.

The upload stage is implemented locally: the [receiver](../packages/admin/README.md#upload-receiver)
reserves bounded spool storage, receives immutable chunks and verifies the full
SHA-256. Every request checks the exact App subject and current deployment
authority; a PUT refreshes them after awaiting its body. Ready receipts indicate
stored bytes only. Authentication/SQLite/recovery tests run through the actual
kit routes, and a disposable Alpine VM verifies the staged engine primitives,
512 KiB HTTP bounds and 128 MiB ordered hashing. This primitive probe does not
establish deployed admin, OCI import or persistent-disk performance acceptance.

The host integration is implemented and functionally verified in a dedicated local VM.
The admin persists intents and private results, including read-only reconciliation
after token revocation. Native Podman experiments confirm isolated normalization
preserves foreign tags and copies the real mapped private source. The actual
importer also passed custody, normalization and shared loading without executing
the image; separate VM probes exercised disk, memory and process limits.
The canonical repository check passes in the dedicated VM. A clean-source
HostImage builds and passes the full eight-boot smoke. The actual admin passes
upload, client-disconnect and default body-deadline recovery tests both directly
and through streaming nginx. Offline OCI packing and the exact engine/compiler
staging are verified. These are controlled local tests; their resource samples
do not establish a global ingress storage quota or flood-resistance guarantee.
The integrated HostImage admin/FIFO/App acceptance also passes: four deployments
exercise initial installation, replacement, failed-readiness rollback and recovery,
with terminal replay and all API results matched to durable host journals and
receipts. The admin container remains unchanged, the final App image matches its
packed artifact, and the App/admin/importer resource limits are verified in use.
The rebuilt admin graph is 421,102 bytes against its 500,000-byte (0.5 MB)
budget; all 525 admin tests pass, including three CLI/API interoperability cases.

The [CLI](../packages/ajo-kit-server/README.md) implements `--token <file>` over
HTTPS and `--resume <id>` for observation without resubmission. It retains App
selection by branch, protects the credential from the build context, bounds
transfers and waits, and reports success only from a terminal host receipt.
Its packed JavaScript plugin loads through published kit in an isolated App;
nine consumer cases pass with build/transport fixtures. Package tests and three
interoperability cases through the actual admin routes also pass. These checks
complement the native host acceptance above.

An isolated Alpine consumer also passed a live test on a temporary DigitalOcean
host with 512 MiB RAM. The installed private CLI performed real Podman builds,
OCI exports and HTTPS uploads for initial deployment, replacement, failed-readiness
rollback and a subsequent healthy deployment. The client was interrupted only
after a durable intent was observed; resuming that ID recovered its terminal
result, and repeating observation left the App container and start time unchanged.
The four actual OCI digests matched API results and host journals; the previous
image and response were restored after failure. The scoped token was revoked
and rejected with 401, and the temporary cloud and local resources were removed
with independent verification. This covers one controlled Linux consumer, not
an external developer's workstation or a supported platform matrix.

A simulated external developer also passed a fresh frozen installation in a
separate Alpine VM using published Ajo/kit and the private CLI tarball. A new
Ajo TSX App compiled with the native compiler, deployed and updated through real
Podman and HTTPS to a disposable local 512-MiB HostImage. Browser checks verified
SSR with JavaScript disabled, loader data, CSS, JSON API and a hydrated counter
for both versions. Repeated observation preserved the deployment. The preview
guard required its separate access grant, and an update invalidated the old grant.
The token was revoked and rejected with 401; both VMs, grants and temporary
consumer resources were removed, with an independent final audit.
This used local test certificates and an operator-provided preview grant; it does
not establish a human consumer's environment or public package distribution.

That fresh App exposed a first-build defect in published kit 0.2.0: its compiler
output parent `dist` must already exist. The simulation used an explicit `mkdir`
without modifying the installed package. A separate source fix creates the parent;
its installed-package regression, all kit gates and native compiler acceptance
pass. That correction is published in `ajo-kit@0.2.1`; the deployment plugin is
published as `ajo-kit-server@0.1.0`. Both exact inspected tarballs were published
with explicit authorization on 2026-09-14, then downloaded anonymously from npm
and matched against their recorded integrity. Compiled files match the accepted
candidates; the CLI release changes only package metadata and documentation.
A fresh anonymous npm consumer passed compiled-package inspection, CLI discovery,
typechecking and first-build/replacement/error cases using a compiler fixture.
The [installation guide](../packages/ajo-kit-server/README.md) includes the npm
installation, a standalone Containerfile, environment ownership, readiness and
private-preview access.

The remaining sequence is:

1. Use the published packages and installation guide with the first human external
   developer. The fresh-App simulation and npm publication are complete; that
   developer's environment remains the next onboarding checkpoint.
2. Treat apps:restore separately, with its own authorization and data-recovery
   drill. Deployment permission must not imply permission to restore data or
   perform unrelated lifecycle operations.

Public npm distribution now covers the CLI plugin. A verified engine/compiler
pair and HostImage are still supplied through the operator's artifact workflow;
this package release does not establish their public distribution channel.

### Backup completion

The remaining work is an operator-ready workflow, not a new backup engine:

- Provide the coordinator's supported OCI packaging and deployment path. The
  current [container contexts](../.oci) do not include a coordinator-specific one.
- Run the complete deployed pipeline: App commits, encrypted capture, remote
  verification, loss of local state, reconnection from the kit and verified
  restoration into an isolated destination. Record time to restore and the
  measured off-host data-loss window. The recorded target is at most one minute;
  this is not an established end-to-end guarantee.
- Finish selection of a recovery point inside a generation, trash/export
  workflows and their operator controls. Current retention keeps a configured
  count of complete generations; it is not the entire historical tiered-retention vision.

The [coordinator harness](../packages/backup/harness.sh) already covers encrypted
units, remote readback, retention, corruption and recovery through a local fake
Drive. It does not replace the complete deployed-system drill.

### Recorded backup evidence

These are sanitized summaries of dated operator records, reconciled for this
roadmap, not new executions or claims about current credentials/provider state.
Raw account-specific receipts remain private; the roadmap is usable without them.

| Recorded on | Observation | Scope and limit |
| --- | --- | --- |
| 2026-08-18 | The original OAuth grant refreshed after more than seven days; upload and byte-exact readback succeeded. | Real Drive access probe. Closed the recorded seven-day refresh question, not indefinite unattended operation. |
| 2026-08-18 | Previously uploaded objects were listed and read after loss of local state, and again after grant revocation and new consent with the same client. | Real Drive recovery probe. Demonstrated object access, not restoration of the complete deployed coordinator/App system. |
| 2026-08-18 | The production engine captured, encrypted, uploaded and read back a 64-MiB SQLite fixture within the probe's memory budget. | Canonical Alpine VM with a local fake Drive; this was not a live-provider memory measurement. |
| 2026-08-19 | A 24-hour engine SQLite synchronous=FULL writer probe completed with contiguous committed rows and a passing integrity check. | Writer durability/latency experiment; not an off-host RPO or complete recovery drill. |

These experiments remain completed for their recorded scope. Relevant code or
environment changes may require a targeted rerun; do not erase existing evidence
or label the whole backup area unverified because end-to-end acceptance remains open.

## Deferred work

| Direction | Activation or decision |
| --- | --- |
| Hosted Git and server-side builds | A concrete workflow needs them. Preserve explicit deployment: pushing source alone must not deploy. Reassess the pinned, secret-free/offline App-build proposal when taking this work on. |
| Additional provider support | A second concrete provider must demonstrate the same host contract before introducing a provider abstraction. |
| Independent build verification | Another party builds or consumes an image. Define the reproducibility/equivalence check against the current manifest contract; do not assume byte-identical qcow2 packaging. |
| Development-platform matrix | A second development environment or external consumer needs support. Verify actual Podman/SSH behavior on Windows, macOS and Linux; do not infer support from one workstation. |
| Durable App control store and reconciliation | Operating real Apps makes manual state management painful. Define the smallest required model; do not reinstate the old generic control-plane design automatically. |
| Operator hardware-backed access and recovery | Revisit before storing irreplaceable data. Host SSH CA management is a later need, historically triggered by a third host or hosted Git. |
| Cloned-host identity handling | Explicitly supporting booted-disk clones requires its own identity/recovery design and proof. Fresh images remain the provisioning path; booted clones are not currently safe substitutes. |
| Additional mail transports in the admin | A consumer needs a provider beyond the existing configuration. Framework transport capabilities are not automatically an admin integration. |

arm64, general server-to-server migration and external monitoring also appear in
the historical vision, but have no active implementation commitment. Older fixed
canary-cycle counts, extra budget/fault-coverage gates and domain-test milestones need re-triage
against current tests and actual demand before activation. Old phase numbers are
not an executable queue or evidence that their features are still missing.

## Maintaining this roadmap

Update status here when implementation or acceptance evidence changes. Keep API
and operator instructions in their owning guides, and execution diaries in dated
receipts. State what each result actually proves; a test, a VM run and a live
provider experiment are different evidence.

An implementation task must select a bounded item and acceptance criteria.
Publication, cloud changes, data-destructive recovery drills and long-running
live verification need explicit authorization; listing them here does not grant it.
