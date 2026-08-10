# Public decisions
This ledger makes the decisions cited by committed code understandable without private development notes.
Each entry states the rule and its rationale; stable slugs are the durable references and legacy codes appear only in headings.

## backups-are-the-operators-hand (was D8)

Real data requires a verified off-host backup. Moving or uploading bytes is
only transport: the backup counts after the destination can open the sealed
copy and a restore proves that the application can run from it.

The operator therefore exports with the database's online backup mechanism,
pulls the result away from the host, verifies the copy itself, and periodically
restores it. This catches torn, incomplete, or inaccessible copies before a
host failure turns them into permanent data loss.

## one-production-runtime (was D19)

The administration application has one production runtime: the ajo engine.
Node remains a development, build, and test host; the default Node face of
`ajo-admin-host` is an explicit development shim, not another way to run the
application in production.

A single launcher and sealed artifact keep database location, capabilities,
shutdown behavior, and packaging on one contract. Maintaining a parallel Node
production path would duplicate those security-sensitive choices and allow
the two paths to drift.

## deploy-replacement-has-a-way-back (was D23)

Replacing a deployed application is allowed only because the previous version
remains recoverable. Before stopping anything, deploy records both the current
image name and immutable image ID. The new version must pass its health gate;
if it does not, deploy removes it, relaunches the recorded image through the
same launcher, and still reports the attempted deploy as failed.

Versions receive permanent tags and successful deploys retain a bounded
history. This makes rollback deliberate and auditable while preventing the
movable build tag or a second launcher from becoming a hidden source of truth.

## app-name-derives-url (was D24)

An application's canonical route is derived from its registered name and the
host's public name; it is never stored as per-application configuration. The
application occupying the host's own port uses the host name itself, while
other names use `<app>.<host>` and composed environment names use the same
rule.

The same name drives the port claim, data leaf, image tag, container, ingress,
and certificate. One identity eliminates hostname flags and prevents these
resources from disagreeing about which application they represent.

## branch-decides-environment (was D25)

The Git branch decides the deployment environment; the developer does not
name one. `main`, `master`, and `production` deploy production, `staging`
deploys `staging.<app>`, and every other branch deploys a preview named with a
short hash of the branch name. The hash does not include the commit, so the
preview URL remains stable as the branch advances.

Deriving the target before the build keeps deployment explicit and
repeatable, avoids user-computed hostnames, and gives temporary previews short
non-disclosing labels while preserving stable identity.

A production application may also be served directly through owner-managed
custom domains, but staging and previews do not inherit them. The owner adds a
domain through the administration application, follows manual DNS
instructions, and ajo-server verifies control, routing, and TLS without ever
receiving credentials for the owner's DNS provider. This keeps custom names
possible without turning an external DNS account into a platform capability.
