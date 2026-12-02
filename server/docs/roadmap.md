# Roadmap

The canonical record of product status, release gaps and deferred directions.
[Architecture](architecture.md) describes what exists; [Operations](operations.md)
describes supported commands.

The goal is a small host that another ajo-kit developer can provision, deploy
to and recover confidently. There is no committed calendar or total execution
order. Listing work here does not authorize implementation, publication or
cloud changes.

## Status

- **Implemented**: the mechanism exists; this is not a production-readiness claim.
- **Partial**: mechanisms exist, but the stated workflow or acceptance evidence is incomplete.
- **Planned**: recorded product work that is not implemented yet.
- **Deferred**: a direction with an activation condition or a decision still needed.

## Implemented baseline

| Capability | Current implementation |
| --- | --- |
| Host foundation | Authenticated offline image builds, first boot, SSH/ingress, TLS issuance, rootless containers and resource limits. See [architecture](architecture.md). |
| App deployment | SSH or App-scoped HTTPS deployment, named versions, readiness, rollback and interrupted-result observation; production, staging and previews derived from branches. See [deployment](../../packages/ajo-kit-server/README.md). |
| Administration | Passkeys, invitations, scoped team access, App controls, logs, live projections, mail alerts and security-update feedback; the HostImage ships it and boot installs it. See [admin](../../packages/admin/README.md). |
| Per-App secrets | Owner changes to an App's environment through the host's journaled replacement, with write-only values. Deployed on the project's public host. |
| Custom App domains | Up to eight verified custom names per production App beside its generated address, each keeping its URL. Deployed on the project's public host with public DNS and TLS. |
| Backup mechanisms | Local App archives, encrypted coordinator units, remote readback, generation retention, restore proofs and recovery-kit primitives. See [backup](../../packages/backup/README.md). |
| Release mechanisms | The build writes one release directory; [release.sh](../src/release.sh) signs its checksums with `ssh-keygen -Y` and verifies them against the release key allowed_signers pins. The artifacts repository is named; nothing is published yet. See [operations](operations.md#sign-and-publish-a-release). |

Do not reopen staging/previews, basic access control, alerting, the backup
coordinator or retention as unimplemented features. Their remaining product and
operational gaps are narrower than their original design phases.

## Planned work

| Work | Status | Completion evidence |
| --- | --- | --- |
| Deployment for external developers and CI | Partial | Revocable, scoped deployment tokens work end to end without the operator's SSH key; failed uploads/deployments cannot escape scope or report success. See the checkpoints below. |
| Operational backup and recovery | Partial | A packaged coordinator is deployed with real Apps; a complete host-loss drill verifies data, identities and recovery from the off-host kit. Measure the protection window and restore time. See [backup completion](#backup-completion). |
| Release for other operators | Partial | Signed HostImages published as releases from a named public artifacts repository with a pinned release key, a durable signing identity and recovery procedure, and an independent consumer reproducing the supported install/deploy path. The shipped admin archive is not yet byte-reproducible from its commit, and the manifest's `admin_sha256` is its only link to that source: find the cause (kit's staged output or the writer's inputs; the CA bundle comes from the preparing machine's Node) and confirm that no path of the preparing machine enters the archive. |
| Host provisioning | Partial | `kit host create --provider local` boots the latest signed release in QEMU on the developer's machine with the local CA; `--provider digitalocean` imports the same release's versioned image through doctl, creates an `s-1vcpu-1gb` Droplet, prints the two A records and waits for them. Both pin the host's SSH key from the list it serves over HTTPS and print the claim link; neither can run for a newcomer until a release is published. The DigitalOcean recipe is tested against a stubbed doctl only. Remaining: the first real DigitalOcean host must confirm the URL import of a GitHub release asset, that the HostImage boots without cloud-init, and that a Droplet reaches its own public name (the host's first certificate waits for that self-probe). DNS records stay manual. |
| Safe host replacement | Planned | Restore a candidate host, validate it, switch traffic safely and exercise rollback without losing or duplicating writes. Requires complete recovery evidence first. App image rollback does not roll back data or migrations. |
| Apps per host bounded by memory | Partial | Tenant Apps share one kernel memory ceiling and the port range no longer binds first. The 384 MiB host reserve is [sized from the peaks](security.md#app-isolation) of the admin, an import and a backup: on a 1 vCPU, 1 GB host, 20 starter Apps ran beside the admin (about 28 MiB each, 25 of them the per-container pasta network process), and a replacement deploy and a backup of every App at that ceiling caused no OOM kill outside `/ajo` while the admin kept answering. Past the ceiling the launch is what the OOM killer takes inside `/ajo`: in the same run with the launch first in line, all 10 kills took launch processes and every running App kept answering, and the containment sweep restarts an App whose pasta is gone. The launch pays instead: a replacement at the ceiling lost its App when its rollback was killed too, which then failed deployment recovery and with it every deployment, lifecycle request and restart until memory was freed by hand ([operations](operations.md#diagnose-an-operation)); a restart at the ceiling can be killed as well, leaving the App stopped; and a killed launch leaves its pasta process behind, about 25 MiB of the ceiling, which nothing reclaims before a larger launch process. Keep headroom for a launch (admission, or less per-App overhead). |
| Unattended operation and degraded recovery | Partial | Observe a successful automatic TLS renewal on an authorized long-lived host; exercise recovery with a degraded host and console-only/no-network conditions. Initial issuance and local failure tests do not close these cases. |

### Deployment for external developers

Token deployment and the npm CLI passed local, QEMU and temporary live-host
acceptance, including a simulated external developer. Remaining checkpoints:

- Follow the [deployment guide](../../packages/ajo-kit-server/README.md) from the
  first human developer's normal environment.
- Run the one-step `kit deploy`, by SSH and by token, against a HostImage built
  from the same commit: its SSH transport, host-key file and failure codes were
  exercised only against an older image, whose deployments report no URL.
- Establish durable HostImage signing and distribution for other operators.
- Keep apps:restore a separate authorization and data-recovery workflow.
- Recheck stylesheet injection in the packaged development host; the production
  App's browser and CSS acceptance does not cover it.

### Backup completion

The remaining work is an operator-ready workflow, not a new backup engine:

- Provide the coordinator's OCI packaging and a deployment path that defines its
  own mounts: the App deployment path refuses the reserved `bkp` name and grants
  no backup mount.
- Run the complete deployed pipeline: App commits, encrypted capture, remote
  verification, loss of local state, reconnection from the kit and verified
  restoration into an isolated destination. Record time to restore and the
  measured off-host data-loss window. The target is at most one minute; this is
  not an established end-to-end guarantee.
- Finish selection of a recovery point inside a generation, trash/export
  workflows and their operator controls. Current retention keeps a configured
  count of complete generations.

The [coordinator harness](../../packages/backup/harness.sh) covers encrypted units,
remote readback, retention, corruption and recovery through a local fake Drive.
Real Drive access, recovery after local loss, a seven-day grant refresh, a
64 MiB capture within the engine memory budget and a 24-hour synchronous writer
completed for their tested scope. None of these replaces the deployed-system drill.

## Deferred work

| Direction | Activation or decision |
| --- | --- |
| Hosted Git and server-side builds | A concrete workflow needs them. Preserve explicit deployment: pushing source alone must not deploy. Reassess the pinned, secret-free/offline App-build proposal when taking this work on. |
| Additional provider support | A second concrete provider must demonstrate the same host contract before introducing a provider abstraction. |
| Independent build verification | Another party builds or consumes an image. Define the reproducibility/equivalence check against the current manifest contract; do not assume a byte-identical compressed image. |
| Development-platform matrix | A second development environment or external consumer needs support. Verify actual SSH behavior on Windows, macOS and Linux; do not infer support from one workstation. |
| Durable App control store and reconciliation | Operating real Apps makes manual state management painful. Define the smallest required model; do not reinstate the old generic control-plane design automatically. |
| Operator hardware-backed access and recovery | Revisit before storing irreplaceable data. Host SSH CA management becomes relevant with a third host or hosted Git. |
| Cloned-host identity handling | Explicitly supporting booted-disk clones requires its own identity/recovery design and proof. Fresh images remain the provisioning path; booted clones are not currently safe substitutes. |
| Additional mail transports in the admin | A consumer needs a provider beyond the existing configuration. Framework transport capabilities are not automatically an admin integration. |

arm64, general server-to-server migration and external monitoring have no active
implementation commitment.

## Maintaining this roadmap

Update status here when implementation or acceptance evidence changes. Keep API
and operator instructions in their owning guides and dated evidence out of live
docs. State what each result actually proves; a test, a VM run and a live
provider experiment are different evidence.

An implementation task must select a bounded item and acceptance criteria.
Publication, cloud changes, data-destructive recovery drills and long-running
live verification need explicit authorization; listing them here does not grant it.
