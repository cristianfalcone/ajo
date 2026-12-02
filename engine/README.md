# Ajo engine

A lightweight JavaScript engine for [ajo-kit](../packages/ajo-kit/README.md)
applications on [ajo-server](../server/README.md) (Alpine Linux / musl), built on
[QuickJS-NG](https://github.com/quickjs-ng/quickjs).

Two deliverables from one tree:

- `ajo-engine` — the production runtime: parserless QuickJS-NG core, an epoll
  host reactor, and the narrow capability surface ajo-kit apps need
  (HTTP/SSE/static, SQLite, crypto, fetch).
- `ajo-engine-compiler` — the build-host toolchain: compiles an ajo-kit app
  into a sealed, precompiled bytecode artifact the runtime loads.

Both are static musl executables for Linux x64, delivered as the npm packages
`ajo-engine` and `ajo-engine-compiler`. ajo-server builds its OCI base image
from the same runtime.

Node is a development/build/test host, not an alternative production runtime.
This is not a general-purpose Node replacement. Production executes sealed
bytecode, not JavaScript or TypeScript source; use ajo-kit to build applications.

## Native packages

The `packages/ajo-engine` and `packages/ajo-engine-compiler` directories at the
monorepo root define direct native npm distributions of the same release pair.
See their [runtime](../packages/ajo-engine/README.md) and
[compiler](../packages/ajo-engine-compiler/README.md) guides for installation and
the verified platform matrix. Building and packaging remain explicit developer
steps; installation never compiles or downloads an additional runtime.

Ajo-authored code uses [ISC](LICENSE). Linked third-party code retains the
[licenses and notices](THIRD_PARTY.md) included in every release.

## Start here

- [Architecture](docs/architecture.md): source map, ownership and runtime scope.
- [Development](docs/development.md): builder setup, commands and verification.
- [Artifact contract](docs/artifact.md): compile, seal and load an application.
- [Security](docs/security.md): trust model, guarantees and deliberate limits.
- [Roadmap](docs/roadmap.md): current work, future priorities and reopening criteria.

Pre-release. Changes to the published artifact and runtime-module contracts
still require coordinated compiler/runtime pins and consumer updates.
The bare name `ajo` belongs to the UI library; engine binaries use `ajo-engine`.
