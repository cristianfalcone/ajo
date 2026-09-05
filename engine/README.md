# ajo-js

A lightweight JavaScript engine for [ajo-kit](https://github.com/cristianfalcone/ajo-kit)
applications on ajo-server (Alpine Linux / musl), built on
[QuickJS-NG](https://github.com/quickjs-ng/quickjs).

Two deliverables from one tree:

- `ajo-engine` — the production runtime: parserless QuickJS-NG core, an epoll
  host reactor, and the narrow capability surface ajo-kit apps need
  (HTTP/SSE/static, SQLite, crypto, fetch). A static musl binary shipped as a
  digest-pinned OCI base image.
- `ajo-engine-compiler` — the build-host toolchain: compiles an ajo-kit app
  into a sealed, precompiled bytecode artifact the runtime loads.

Node is a development/build/test host, not an alternative production runtime.
This is not a general-purpose Node replacement. Production executes sealed
bytecode, not JavaScript or TypeScript source; use ajo-kit to build applications.

## Start here

- [Architecture](docs/architecture.md): source map, ownership and runtime scope.
- [Development](docs/development.md): builder setup, commands and verification.
- [Artifact contract](docs/artifact.md): compile, seal and load an application.
- [Security](docs/security.md): trust model, guarantees and deliberate limits.
- [Roadmap](docs/roadmap.md): current work, future priorities and reopening criteria.

Pre-release. Changes to the published artifact and runtime-module contracts
still require coordinated compiler/runtime pins and consumer updates.
The bare name `ajo` belongs to the UI library; engine binaries use `ajo-engine`.
