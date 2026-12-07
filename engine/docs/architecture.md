# Architecture

The Ajo engine (`engine/`) runs ajo-kit applications as small, isolated Linux processes.
It owns execution and native capabilities; ajo-kit owns the application
framework, and ajo-server owns deployment, containers and host operations.

## From source to a running app

1. ajo-kit builds JavaScript modules, client assets and a compiler descriptor.
   Node hosts that development/build step only.
2. `ajo-engine-compiler` validates the declared module graph, compiles it with
   QuickJS-NG and writes a [sealed artifact](artifact.md).
3. `ajo-engine` validates the artifact and pin, installs its native modules
   and precompiled prelude, then evaluates the entry module.
4. The reactor dispatches I/O, timers and worker completions and drains
   JavaScript jobs. The process remains single-threaded for JavaScript.

The production binary has no parser, source evaluation, REPL, Node module
loader or native add-on loader. Upstream `qjsc`, which precompiles the prelude,
and the test262 compiler/runner are build or verification tools, not runtime
features.

## Source map

| Owner | Files | Responsibility |
|---|---|---|
| Engine core | `vendor/quickjs/`, `patches/`, `src/context.h` | Upstream VM plus reviewed patch stack and the admitted intrinsic profile |
| Artifact pipeline | `src/compiler.c`, `src/tool.h`, `src/engine.c`, `src/artifact.h` | Compile, describe, validate and execute sealed modules |
| Prelude | `runtime/prelude.js`, `src/prelude.h` | Pure-JS web-style globals compiled into the runtime |
| Reactor and workers | `src/loop.c`, `src/loop.h`, `src/pool.c`, `src/pool.h` | epoll, timers, signal shutdown, job draining and native worker completions |
| HTTP and outbound I/O | `src/http.c`, `src/static.c`, `src/filebody.h`, `src/net.c`, `src/http1.h` | HTTP/1.1, bounded bodies, SSE, static files, DNS and TLS |
| App authority | `src/app.c`, `src/fs.c`, `src/io.h`, `src/ipc.c` | App configuration, declared filesystem roots, durable file output and exact FIFO writes |
| Persistence | `src/sqlite.c`, `src/pages.c` | SQLite, consistent backups and parent-bound page deltas |
| Cryptography | `src/crypto.c`, `src/argon2.c`, `src/verify.c`, `src/ed25519.c`, `src/age.c`, `src/sha256.c` | Crypto bindings and streaming backup encryption |
| Module contract | `src/modules.h`, `src/runtime.internal.h` | Export registry and shared native binding helpers |
| Verification | `scripts/`, `tests/`, `src/test262-*` | Build/gates, black-box fixtures and isolated parserless conformance tooling |

`vendor/quickjs/` stays upstream-verbatim, with provenance in its `VENDOR`
file. Build scripts apply ordered patches to a disposable copy. Host code
uses public QuickJS APIs; compiler scan hooks that require private VM data
live in the patch stack. `vendor/tweetnacl/` has its own provenance.

## App-facing modules

The module/export registry is `src/modules.h`; consumer declarations live
in ajo-kit's `runtime.d.ts`. Do not create another generated or hand-maintained
export list here. Imports require the artifact's declared capabilities.

| Module | Use |
|---|---|
| `runtime:http` | Serve requests, stream SSE and serve static files |
| `runtime:net` | Bounded HTTP(S) requests with buffered or on-demand response reads |
| `runtime:sqlite` | Database connections, statements and backup |
| `runtime:crypto` | Hashing, signatures, Argon2id and age encryption |
| `runtime:app` | App roots, environment, process information and shutdown hooks |
| `runtime:fs` | Confined file operations, directory watches and page deltas |
| `runtime:ipc` | Atomic, nonblocking writes to exact declared FIFOs; never exec |

Web-style globals are a deliberate subset, not browser or Node parity.
Fetch buffers the response by default. With `{ stream: true }`, it resolves
at the final response headers. Iterate `response.body` with `for await` for
nonempty `Uint8Array` chunks, or consume it once with `text()`, `json()` or
`arrayBuffer()`. The first `next()`, `return()` or body method sets
`bodyUsed`. Leaving the loop early closes the connection. In either mode,
if `Content-Length` declares a response body larger than `maxBody`,
`fetch()` rejects with `EBODYLIMIT` at the headers.

For a streaming `runtime:net.request`, `promise` yields the status, reason
and headers. Each `read()` yields one chunk or `null` at EOF. One read may
be pending at a time. Between reads the transport removes the socket from
epoll. The next read consumes retained input, including any unread plaintext
in the current TLS record. Further socket reads wait for the reactor.
`abort()` closes the exchange.

Intl is a frozen en-US/UTC formatting subset, not ECMA-402. Unsupported
surfaces must remain explicit; see their fixtures and the security limits.

## Ownership and lifetime

QuickJS values, strings and atoms carry explicit borrowed/owned/consumed
contracts in native code. Worker jobs contain native data, never JS values
accessed by worker threads. DNS and Argon2 use the pool, which starts on the
first submitted job; ordinary SQLite and signature verification remain
synchronous.

Native deadlines and quotas use native reactor APIs, not writable JS globals.
Unhandled promise rejections are fatal. Shutdown stops new work and drains
under a deadline; pool teardown precedes reactor teardown. File-response
ownership transfers to the connection, which closes it once.

These are real responsibilities. Do not flatten lifetime or authority checks
to remove lines, or add adapters merely to hide a long function. A refactor
must reduce what callers need to know while preserving behavior and ownership.
