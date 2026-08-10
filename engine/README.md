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

Layout: `vendor/quickjs/` is upstream QuickJS-NG, verbatim, pinned by
`vendor/quickjs/VENDOR`; `patches/` is the ordered patch stack; `src/` is all
AJO host code (runtime, compiler, precompiler, test262 tools); `tests/` holds
fixtures and test suites. Pre-release; nothing here is stable yet.
