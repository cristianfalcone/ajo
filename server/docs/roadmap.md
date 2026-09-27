# Roadmap

Reconciled on 2026-09-16. This is the canonical record of product work,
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
| Backup mechanisms | Local App archives, encrypted coordinator units, remote readback, generation retention, restore proofs and recovery-kit primitives. See [backup](../packages/backup/README.md). |
| Release mechanisms | No signing mechanism: the builder's checksums and manifest are integrity data, not a signature. Published, signed HostImages are future work. |

Do not reopen staging/previews, basic access control, alerting, the backup
coordinator or retention as unimplemented features. Their remaining product and
operational gaps are narrower than their original design phases.

## Planned work

| Work | Status | Completion evidence |
| --- | --- | --- |
| Deployment for external developers and CI | Partial | Revocable, scoped deployment tokens work end to end without the operator's SSH key; failed uploads/deployments cannot escape scope or report success. See the sequence below. |
| Operational backup and recovery | Partial | A packaged coordinator is deployed with real Apps; a complete host-loss drill verifies data, identities and recovery from the off-host kit. Measure the protection window and restore time. |
| Release for other operators | Planned | Signed HostImages published as releases (a simple `ssh-keygen -Y` signature), a durable signing identity and recovery procedure, and an independent consumer reproducing the supported install/deploy path. |
| Host provisioning | Planned | A supported, repeatable path to import an image and provision a host; automate the currently manual provider/DNS steps only within an explicit scope. |
| Safe host replacement | Planned | Restore a candidate host, validate it, switch traffic safely and exercise rollback without losing or duplicating writes. Requires complete recovery evidence first. App image rollback does not roll back data or migrations. |
| Per-App secret management | Implemented and deployed | Owner administration and its host protocol passed source, browser, native engine and canonical gates, including real-Podman replacement, rollback, interrupted recovery and reboot. The accepted admin artifact is deployed publicly; running image identities, readiness and private environment metadata were verified. |
| Custom App domains | Implemented and deployed | App settings retain the generated address alongside custom domains. Public wildcard DNS, valid TLS and HTTP 200 are verified for both ajo.dev and ajo-site.panel.ajo.dev, with each URL preserved. Registry, TXT admission, retirement and Owner configuration retain their prior acceptance. |
| Unattended operation and degraded recovery | Partial | Observe a successful automatic TLS renewal on an authorized long-lived host; exercise recovery with a degraded host and console-only/no-network conditions. Initial issuance and local failure tests do not close these cases. |

### Deployment for external developers

App-scoped HTTPS deployment and the npm CLI are implemented. The admin manages
the caller's own 90-day deployment credentials, checks current App grants on
every operation and separates deploy from lifecycle and restore authority.
Upload verification, journaled replacement, readiness, rollback and observation
without resubmission are described in the [admin](../packages/admin/README.md),
[CLI](../packages/ajo-kit-server/README.md) and [security](security.md) guides.

Recorded acceptance on 2026-09-14:

| Evidence | Proven scope | Remaining limit |
| --- | --- | --- |
| Package and API suites | Credential scope/revocation, bounded upload, recovery and CLI/admin interoperability. Admin graph: 421,102 bytes against its 500,000-byte budget. | Fixtures do not prove a deployed host or general ingress flood resistance. |
| Dedicated Alpine builder and HostImage | Full repository check and eight-boot smoke; native OCI normalization/custody/limits; integrated initial deploy, replacement, failed-readiness rollback and recovery with durable receipts. | Controlled local execution; source/artifact-specific evidence. |
| Temporary DigitalOcean host, 512 MiB | Real Podman builds, OCI exports and HTTPS deployments; interrupted observation resumes without a new deployment; image digests, receipts and journals agree. Token revocation returned 401. | One controlled Linux consumer, not a workstation/platform matrix. Resources were removed. |
| Simulated external developer, separate Alpine VM | Fresh installed packages, a new TSX App, native compilation, deploy/update and private-preview grant rotation. Browser verified SSR, CSS, API and hydration. | Operator-provided artifacts/grants and local certificates. Both VMs and credentials were removed. |
| Public npm consumer | Exact ajo-kit@0.2.1 and ajo-kit-server@0.1.0 tarballs, anonymous integrity/download/install, CLI discovery and first-build/replacement/error cases. | Compiler fixture for this package gate; native compilation belongs to the separate VM acceptance. |

The new App exposed a missing `dist` parent on its first compiler build; core
0.2.1 fixes it and passed the full kit gates and native acceptance. The public
CLI's executable files match the accepted private candidate. Its
[installation guide](../packages/ajo-kit-server/README.md) owns the current
npm/build/image/environment/readiness/preview workflow.

Remaining checkpoints:

- Follow that guide from the first human developer's normal environment.
- Establish durable HostImage signing and distribution for other operators.
  Matching `ajo-engine@0.1.0` and `ajo-engine-compiler@0.1.0` tools are already
  published on npm for Linux x64; their anonymous native consumer is accepted.
- Keep apps:restore a separate authorization and data-recovery workflow.
- Recheck stylesheet injection in the packaged development host: a prior served
  client omitted CSS although the production graph emitted it. This is separate
  from the production App's successful browser/CSS acceptance.

### Custom App domains

The [Domains screen](../packages/admin/README.md#production-domains) requires a
browser session with global `config:manage`, ignores Bearer credentials like
every page route, and binds each operation to its App settings route. The host owns state;
the admin observes correlated private receipts and public active-domain rows.

Local acceptance on 2026-09-15 includes dedicated Alpine protocol tests, real
BusyBox TXT resolution against a local DNS fixture, the combined image build and
eight-boot smoke. On that final image, a native App passed HTTPS routing, reboot
persistence, retirement and rejection of unknown hosts/SNI. Certificates were
issued by a local stand-in. The final admin artifact and its browser/native flow
are also accepted locally.

Public acceptance on 2026-09-15 deployed the admin and ajo.dev on the authorized
512-MiB host. Real DNS/TXT admission and the correlated domain check succeeded;
ajo.dev returned HTTPS 200 with a valid public certificate, and unknown Host/SNI
values were rejected. Initial issuance exposed an HTTP-01 file-permission defect;
the fix preserves private key permissions and passed a focused regression,
canonical checks and a rebuilt image's eight-boot smoke before delivery.
Initial issuance does not establish unattended renewal or sustained operation.
See [Operations](operations.md#custom-production-domains-host-integration) for
the supported sequence.

### App settings and multiple addresses

The deployed admin groups Domains and Secrets under App settings and moves
personal tokens into Profile. The Apps overview emphasizes addresses, status and
memory, with host diagnostics behind a details disclosure. Admin typecheck and
574 tests pass; a separate fixture preview has passed desktop/mobile layout checks.
The admin build uses 461,754 bytes of its 500,000-byte serving-JavaScript budget.

The multiple-address update retains the generated address plus up to eight custom
names, preserving the URL of each. The host supplies a bounded per-App origin
manifest, and kit/auth use the current admitted address for browser forms while
preserving canonical `APP_URL`. Dedicated Alpine domain tests cover sibling
retention, limits, rollback and refusal to remove a stopped App's canonical name.
The isolated package consumers pass: kit has 1,088 tests, browser journeys have
54 passes and one skip, and the real site snapshot passes typecheck, five tests
and its production build. The six-package tarball consumer and release-artifact
gates also pass.

The candidate passes the complete Alpine host gate, including rejection of a
runtime without the origin contract and restoration of the exact previous image
with its aliases intact. A clean-source image with `linux-virt 6.18.52-r0` passes
the full eight-boot QEMU smoke; the running kernel is `6.18.52-0-virt`. Native
checks cover three HTTPS addresses, adding an alias without restarting the App,
authenticated forms, cross-alias rejection and unknown Host rejection. The real
site also serves pages and assets through its custom and generated addresses in
the VM. These checks use local DNS and synthetic certificates, not public ACME.

Starting and restarting resume the prepared launcher, and activating a stored
App version is a journaled deployment; Host admission belongs to the runtime,
not to a host probe. The lifecycle regression suite and complete
Alpine host gate pass, including immutable-image rollback and reporting failed
cleanup honestly. The coordinated releases `ajo-kit@0.3.2`, `ajo-kit-auth@0.6.1`
and `ajo-kit-server@0.1.1` are published; anonymous registry downloads match the
reviewed tarballs. Auth and the deployment plugin require kit `^0.3.2`.

Public acceptance on 2026-09-16 deployed the compatible admin and site artifacts
on the existing 512-MiB host. The DNS-only wildcard for *.panel.ajo.dev resolves
to that host. Independent requests using public DNS and normal TLS trust return
HTTP 200 for the panel login and both site addresses, including documentation,
technology pages and the JavaScript asset. Each site address preserves its URL.
The host verified exact image identities and unchanged environment and private
key files. The dedicated VM additionally passed the complete update, rollback,
reapply and reboot sequence, preserving writes made after the update. These
checks do not establish unattended certificate renewal or a human consumer gate.

### App secrets

The [Secrets screen](../packages/admin/README.md#per-app-secret-replacement) and
its host protocol passed source, browser, native engine and canonical checks.
On 2026-09-15, the final image passed real-Podman replacement,
applied-configuration and APP_URL checks, interrupted recovery, retry and reboot.
The interruption exercise covers one supervisor cut during replacement; it is not
an exhaustive fault matrix. The accepted admin and website artifacts are now
running on the public host, with exact image identities, readiness and private
environment ownership/modes verified. These deployment checks do not replace
the local transaction tests or the human Owner's first passkey registration.
[Operations](operations.md#replace-app-secrets) describes the complete-set
replacement and correlated-result workflow.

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
