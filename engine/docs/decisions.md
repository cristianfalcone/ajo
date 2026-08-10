# ajo-js architectural decisions

This is the public, canonical ledger for decisions that constrain ajo-js.
Each entry records a stable decision and its rationale; code cites its kebab-case slug.

## one-production-runtime (was D19)

`ajo` is the only supported production runtime. Node remains a development,
build, and test host for tools such as Vite, test runners, and package builds;
Node launchers, production images, and production-serving paths are not part of
the product. The browser remains a separate supported runtime for client code.
Production acceptance compares the development server with sealed `ajo`
artifacts and is anchored by the development suite and engine fixtures rather
than a Node production reference.

**Why:** maintaining a second server runtime would duplicate every integration
seam, test matrix, and failure mode for a deployment target that ajo-js does
not ship.

## parserless-production-profile (was D2)

The tree has two profiles. `ajoc` is the full build host with the parser,
bytecode writer, and precompiler. `ajo` is a static, stripped production
runtime built with `QJS_DISABLE_PARSER`; it reads bytecode but cannot evaluate
source text or construct functions from strings, and it creates only the
required intrinsic set through `JS_NewContextRaw`. App artifacts are sealed
by the trusted build pipeline and are version-locked to the runtime's bytecode
format and configuration, so a runtime upgrade requires an app rebuild.

**Why:** removing the parser is the largest direct size reduction and removes
dynamic source compilation from the production attack surface. QuickJS-NG
bytecode is not a stable cross-version format, so accepting mismatched
artifacts would be unsafe.

## ajo-kit-capability-surface (was D4)

The runtime exposes web-standard globals where a standard fits and narrow
`runtime:*` modules for host capabilities such as HTTP, SQLite, cryptography,
and app configuration. `runtime:sqlite` implements the contract required by
the ajo-kit database driver, not the better-sqlite3 API. Unsupported `node:`
imports fail at build time; compatibility facades may be bundled into an app
during migration but are never built into `ajo`.

**Why:** ajo-js exists to run ajo-kit applications, not to emulate Node. A
contract-derived surface is smaller, more auditable, and avoids restoring the
weight and ambient authority removed with Node.

## vendor-verbatim-patch-stack (was D1)

`vendor/quickjs/` is an upstream-verbatim QuickJS-NG tree pinned by tag. Engine
changes enter through a small, ordered patch stack with narrow, default-on
upstream guards. AJO host code stays outside the vendor tree and uses public
QuickJS APIs. Vendor updates rebase the patch stack and run the full gates,
including size and performance comparisons.

**Why:** QuickJS-NG intentionally concentrates code in a few large translation
units. Editing or deeply reorganizing that tree would turn each upstream
update into a costly merge; a narrow patch stack keeps fixes flowing without
committing ajo-js to a permanent fork.

## custom-epoll-reactor (was D3)

Production uses an epoll reactor with eventfd wakeups, heap timers,
nonblocking HTTP, a fetch-style client, and a bounded native worker pool. Each
readiness dispatch is followed by draining the QuickJS job queue to
exhaustion. JavaScript remains single-threaded, and `quickjs-libc`, `std`, and
`os` are development tools only.

**Why:** the stock QuickJS loop uses level-triggered polling, linear timers,
limited callback dispatch, and synchronous process-based networking. Those
properties are unsuitable for a dense, hardened application server. Native
JavaScript workers would also add per-thread memory that conflicts with the
density objective.

## container-first-deployment (was D5)

Production ships a digest-pinned base image containing the static `ajo`
binary, with thin per-app artifact layers. Apps continue to run inside the
existing rootless Podman isolation boundary; native-on-host execution is not a
supported deployment mode. The existing ajo-server deployment, agent, and
admin pipeline remains unchanged.

**Why:** rootless containers are the security boundary between an app and the
privileged host operations service. Shared base layers preserve most of the
density benefit without expanding the effect of an app compromise. This may
be reconsidered only if measured container overhead dominates.

## fail-closed-feature-evidence (was D20)

Each app artifact contains a versioned aggregate feature scan and a hashed
per-module scan. The evidence records normalized imports, final bytecode
opcodes, referenced global atoms, and a complete partition of feature states
into `required`, `absent`, or `uncertain`, with explicit uncertainty reasons.
`ajo` validates that evidence and rejects a required unsupported feature
before opening bytecode. The guarded feature families include
Array.fromAsync, Atomics and SharedArrayBuffer, DisposableStack classes,
disposal symbols, dynamic code, iterator helpers, and WeakRef and
FinalizationRegistry.

Final bytecode is authoritative for opcodes and atoms, while narrow
build-host-only parser hooks preserve facts that optimization can erase, such
as dynamic import and dynamic `globalThis` access. Uncertainty blocks an
engine feature cut.

**Why:** artifact integrity and capability declarations alone cannot prove
that removing a language feature is safe. Treating ambiguous evidence as
absence would allow the build host and production runtime to disagree about
an app's semantics.

## manifest-declared-path-authority (was D18)

Filesystem and IPC authority is declared exactly in the artifact manifest.
Importing `runtime:fs` without a declared root or `runtime:ipc` without a
declared pipe fails at module load, and calls remain confined to the declared
paths. Filesystem roots are absolute and canonical; access uses Linux
`openat2` beneath the selected root, with a realpath-prefix fallback. FIFO
writes require an exact declared path, an existing non-symlink FIFO, a
nonblocking open, and one write no larger than `PIPE_BUF`.

**Why:** the admin application needs bounded projections, atomic configuration
writes, and a typed operations pipe, not ambient filesystem or process
authority. Process spawning remains forbidden, and privileged container
operations stay behind the host service.

## fatal-unhandled-rejections (was D14)

An unhandled promise rejection is fatal: `ajo` logs the reason and stack, then
exits with status 1. A rejection handled later in the same job drain is
cleared; otherwise the check runs after every drain. There is no opt-out flag.

**Why:** an app with an unhandled rejection is in an unknown state. It must
fail loudly and let the container supervisor restart it instead of remaining
available in a partially broken state. The behavior also matches established
Node application expectations.

## frozen-intl-profile (was D13)

The runtime implements a closed, deterministic Intl subset: locale `en-US`,
timezone UTC, `Intl.DateTimeFormat(...).format`,
`Intl.RelativeTimeFormat(...).format`, and the three
`Date.prototype.toLocale*` methods required by ajo-kit SSR. The supported
DateTimeFormat fields are short or numeric date fields and 12-hour time
fields, plus `dateStyle: 'medium'` and `timeStyle: 'short'`.
RelativeTimeFormat supports `numeric: 'auto'` or `'always'`, long style, and
the second, minute, hour, and day units. `formatToParts` and `resolvedOptions`
reject explicitly; all other Intl constructors and helpers are absent.
Unsupported locales, zones, option keys or values, and units fail with a
named error. Extending the surface requires a new public decision.

The implementation is precompiled JavaScript that uses UTC getters only. It
is not ECMA-402 conformance, and ICU is not part of the runtime.

**Why:** the application surface needs deterministic SSR formatting, while
ICU and general ECMA-402 support are disproportionate to the production image
budget. A fail-closed profile avoids silently locale-dependent output.

## precompiled-runtime-prelude (was D11)

Pure-JavaScript web APIs are authored in `runtime/prelude.js`, compiled to
bytecode during the build, embedded in `ajo`, and executed before the app
entry. C bindings provide only primitives that require system calls, such as
networking, timers, cryptography, and SQLite. The prelude is trusted host code
and is versioned with the same engine lock as app artifacts.

**Why:** the parserless runtime cannot evaluate JavaScript source at startup,
but APIs such as AbortController, Headers, Response, and fetch orchestration
are clearer and safer in JavaScript than in C. Precompilation preserves that
implementation choice without restoring a production parser.

## bounded-fetch-subset (was D12)

Fetch uses a C HTTP/1.1 transport with verified TLS, worker-pool DNS, bounded
request and response bodies, and chunked and Content-Length decoding. The
JavaScript prelude implements `fetch`, `Headers`, and `Response` above that
primitive. Network failures are `TypeError` values with stable codes: `EDNS`,
`ECONNECT`, `ETLS`, `EPROTO`, or `EBODYLIMIT`. Aborts surface the signal's
reason. TLS requires certificate verification against the Alpine CA bundle,
with an explicit test and private-CA override. Redirects are limited to five;
303 changes to GET, while 307 and 308 preserve the method. The Request class,
streaming bodies, and general Web Streams are outside this contract.

**Why:** ajo-kit's mail and webhook consumers require bounded payloads and a
stable retry taxonomy, not a browser-complete networking stack. Fixed limits
prevent an untrusted peer from turning a convenience API into unbounded
memory use.

## off-thread-argon2id (was D9)

`runtime:crypto` implements Argon2id hashing and verification with the Alpine
static Argon2 library and fixed parameters `m=19456`, `t=2`, `p=1`. Work runs
on a native thread pool bounded to `min(4, nproc)` workers; workers never enter
QuickJS, and the main thread resolves completion through the reactor. An idle
pool does not keep the event loop alive, while an outstanding job does.

**Why:** Argon2 intentionally consumes substantial memory and CPU. Running it
on the single JavaScript thread would stall every HTTP and SSE connection;
bounded native concurrency preserves responsiveness and caps resource use.

## focused-crypto-stack (was D10)

mbedTLS provides TLS, ECDSA P-256 verification for ES256, and RSA PKCS#1 v1.5
verification for RS256 through its PSA API. Ed25519 verification for WebAuthn
EdDSA uses a small, clearly provenanced public-domain implementation because
the Alpine mbedTLS configuration does not provide Ed25519 signatures. CBOR and
COSE parsing remains in ajo-kit; the host imports keys and verifies
signatures.

**Why:** one primary library covers both HTTPS clients and the dominant
WebAuthn algorithms. Adding OpenSSL or all of libsodium solely for Ed25519
would impose disproportionate image cost, while a focused verifier supplies
the missing primitive.

## alpine-static-sqlite (was D8)

`runtime:sqlite` statically links the SQLite library supplied by the pinned
Alpine build environment rather than vendoring the amalgamation or adding a
shared-library dependency. The SQLite version therefore follows the target
Alpine input and is updated with that environment.

**Why:** using the distribution's musl-built static archive is reproducible,
keeps the runtime a single static binary suitable for a scratch image, and
keeps the runtime and deployment host on the same SQLite version.

## explicit-request-context (was D15)

The runtime provides no AsyncLocalStorage-equivalent. ajo-kit passes request
and action context explicitly. Async-context machinery may be reconsidered
only if a concrete application API cannot accept a context parameter.

**Why:** a correct AsyncLocalStorage equivalent requires promise and job
interception that QuickJS-NG does not expose publicly. Adding engine hooks and
their upstream maintenance burden solely for API-shape compatibility is not
justified.

## structural-cross-boundary-state (was D17)

Kit objects that cross a host boundary carry their required behavior and
state on the object itself. Modules must not keep cross-boundary associations
in identity-keyed module-local registries. Multiple instances of a module in
the development adapter, SSR graph, or engine prelude are a supported
topology.

**Why:** an object created by one module instance cannot be found in a
WeakMap owned by another instance, even when both instances came from the
same source. Structural state keeps the contract valid across bundlers and
hosts and prevents silent queue or lifecycle failures.

## secure-cookies-follow-app-scheme (was D16)

Session and CSRF cookies include `Secure` if and only if the configured app
URL uses HTTPS. Build mode and `NODE_ENV` do not control the flag.

**Why:** `Secure` describes the actual transport. Marking cookies secure on a
plain-HTTP test or development endpoint causes conforming clients to reject
them, while production deployments remain protected by their HTTPS app URL.

## explicit-production-source-stripping (was D21)

`ajoc` strips source text from every production seal but preserves bytecode
debug information. A leading `--keep-source` option creates an explicit
source-bearing debug seal without changing application authority, the
artifact schema, or the engine pin. Stripped artifacts retain exception text,
function names, module filenames, line and column locations, and the named
`[native code]` fallback for `Function.prototype.toString`. Repeated seals of
the same input must be byte-identical.

**Why:** removing source text reduces artifact and private memory cost without
weakening the minimum incident-diagnosis contract. Stripping debug data as a
second optimization would sacrifice useful failure attribution without a
demonstrated benefit.

## parserless-test262-gate (was D22)

Gate 2A compiles admitted test262 inputs with the full build host and executes
the sealed bytecode on the parserless runtime profile. Its versioned manifest
and exact exclusion ledger are validated against the pinned test262 checkout.
Each test runs in a fresh process, resolves only embedded modules, drains
jobs, checks asynchronous and module completion, and requires exact
runtime-negative error types. The test-only host surface is limited to
`print`, `$262.detachArrayBuffer`, `$262.codePointRange`, `$262.global`, and
asynchronous completion accounting. Parse and resolution negatives remain
full-compiler checks and do not count as parserless executions.

**Why:** running source through full QuickJS-NG cannot prove the parserless
production profile. Compile-first execution, exact admission, process
isolation, and zero non-pass results prevent broad exclusions or test-only
hooks from weakening the product runtime.

## canonical-test262-snapshot (was D7)

The full test262 gate compares against
`scripts/test262.errors.txt`, a versioned snapshot generated on the canonical
Alpine/musl builder. The upstream snapshot remains untouched. Regeneration is
allowed only for a vendor update or an intentional semantic change and must
be performed with the update mode, verified immediately in exact-comparison
mode, and reviewed entry by entry; growth is treated as a possible regression.

**Why:** known-failure message text is environment-dependent, so the upstream
snapshot is not byte-reproducible on the production toolchain. A canonical
local snapshot makes the gate honest without tolerating unexplained drift on
every run.

## attribution-required-for-footprint-changes (was D23)

Footprint changes land only when attributable private residency clears the
measurement threshold. Migration-labelled chunks are not unload units:
`ajo` frees their raw buffers, while QuickJS retains evaluated modules as
context roots and exposes no public unload operation. The observed upper
bounds for migration-only code, worker stacks, and SQLite live allocations do
not justify a module-unload API, a two-context migration protocol, eager
worker-pool changes, or a custom SQLite profile.

**Why:** source size, serialized chunk size, reserved address space, and
static archive size are not evidence of per-app private memory. Invasive
lifetime or build changes below the noise floor would add failure modes and
upstream cost without improving application density.

## documentation-contract (was D6)

Committed source and public documentation use English. This file is the
canonical public architectural decision ledger, and quantitative results are
kept separate from architectural rationale. Documentation changes with the
behavior it describes rather than accumulating stale history.

**Why:** a small, purpose-specific documentation set keeps current contracts
discoverable and prevents transient measurements or implementation history
from obscuring the decisions that still constrain the code.
