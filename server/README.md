# ajo-server

An Alpine Linux host image and administration tools for running
[ajo-kit](https://github.com/cristianfalcone/ajo-kit) applications on ajo-engine.

DigitalOcean is the current image target. The project is experimental: it has
working builds, deployments and recovery tests, but no supported release
service or automated host replacement.

## Start here

| Task | Guide |
| --- | --- |
| Understand the system and find its implementation | [Architecture](docs/architecture.md) |
| See implemented, planned and deferred work | [Roadmap](docs/roadmap.md) |
| Set up a builder, change code and run checks | [Development](docs/development.md) |
| Build a host, deploy Apps and operate it | [Operations](docs/operations.md) |
| Understand privileges and security limits | [Security](docs/security.md) |

## Quick start

1. Install the workspace and run its checks as [Development](docs/development.md) describes.
2. Prepare the admin archive, build a HostImage on a disposable Alpine builder and provision a host: [Operations](docs/operations.md#build-and-provision-a-host).
3. Claim the admin the host installed at boot: [Operations](docs/operations.md#configure-the-admin).
4. Deploy other Apps with `kit deploy`, by App token over HTTPS or by SSH key: [ajo-kit-server](packages/ajo-kit-server/README.md).

## What is included

- A network-isolated image build from a reviewed Alpine package lock.
- First boot, SSH access, nginx/TLS, rootless Podman and resource limits.
- An administration App with passkeys, live host data, typed operations and alerts.
- SSH and App-token deployment with named versions and rollback.
- Local App-data backups and a separate encrypted SQLite backup coordinator.

The HostImage and App artifacts are separate builds. The image ships the admin,
which the host installs at boot; it does not include a configured backup
destination.

**ajo-engine is the only production App runtime.** Node runs development,
build tools and JavaScript tests; it is not installed as an App runtime.

## Packages

| Package | Responsibility |
| --- | --- |
| [admin](packages/admin/README.md) | Host administration UI and server handlers |
| [admin-host](packages/admin-host/README.md) | Admin access to engine capabilities and its development adapter |
| [ajo-kit-server](packages/ajo-kit-server/README.md) | The kit deploy and kit host commands, token transport, SSH helper and local host |
| [backup](packages/backup/README.md) | The bkp coordinator: SQLite capture, encryption and remote verification |

The `ajo-kit-server` CLI plugin is distributed through npm; the other workspace
packages are private. The admin consumes published ajo-kit dependencies;
sibling source checkouts are not required.

## Release limits

A successful test run is evidence for that test's scope, not a production
readiness claim. The [roadmap](docs/roadmap.md) owns remaining release and
product work. Existing deployments and local artifacts are not a public release
channel.
