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
| Work on the repository as an AI agent | [AGENTS.md](AGENTS.md) |

## What is included

- A network-isolated image build from a reviewed Alpine package lock.
- First boot, SSH access, nginx/TLS, rootless Podman and resource limits.
- An administration App with passkeys, live host data, typed operations and alerts.
- SSH deployment with named versions and rollback.
- Local App-data backups and a separate encrypted SQLite backup coordinator.

The HostImage and App artifacts are separate builds. The image does not include
the admin or a configured backup destination.

**ajo-engine is the only production App runtime.** Node runs development,
build tools and JavaScript tests; it is not installed as an App runtime.

## Packages

| Package | Responsibility |
| --- | --- |
| [admin](packages/admin/README.md) | Host administration UI and server handlers |
| [admin-host](packages/admin-host/README.md) | Admin access to engine capabilities and its development adapter |
| [ajo-kit-server](packages/ajo-kit-server/README.md) | The kit deploy command, token transport and SSH helper |
| [backup](packages/backup/README.md) | SQLite capture, encryption, remote verification and restore tooling |

The `ajo-kit-server` CLI plugin is distributed through npm; the other workspace
packages are private. The admin consumes published ajo-kit dependencies;
sibling source checkouts are not required.

## Development commands

With the Node version declared by the packages and the pnpm version declared
in [package.json](package.json):

~~~sh
pnpm install --frozen-lockfile
pnpm dev
pnpm typecheck
pnpm test
pnpm build
~~~

The last command prepares the App bundle and compiler descriptor. Producing
bytecode uses the pinned ajo-engine-compiler, installed on Linux x64; see
[Development](docs/development.md).

Linux image, shell and boot checks run on a dedicated disposable Alpine builder:

~~~sh
./tests/test.sh check
doas ./src/build.sh digitalocean
./tests/smoke.sh <release-directory>
~~~

The build requires a clean committed source tree and a populated, verified
input cache. [Development](docs/development.md) describes those prerequisites.

## Release limits

A successful test run is evidence for that test's scope, not a production
readiness claim. The [roadmap](docs/roadmap.md#planned-work) owns remaining release
and product work, with [completed backup evidence](docs/roadmap.md#recorded-backup-evidence)
separated from full-system acceptance. Existing deployments and local artifacts
are not a public release channel.
