# Roadmap

This is the current public roadmap. Architecture describes what exists;
this file records unfinished work and the conditions for reopening decisions.
Historical experiments and deployments are evidence, not a claim about a host
that is running today. No release date or external mutation is implied.

## Completed: repository consolidation (2026-09-12)

The first documentation and source tranche removed accumulated LLM-agent
iteration residue without changing the published runtime or artifact surface.
Public architecture, development, security, artifact and roadmap documents now
have distinct owners. The ten recorded code findings were closed with bounded
changes: malformed test262 handling, stale build/rehearsal paths, automatic
surface checks, default source stripping, shared validation, HTTP byte ownership,
atomic header replacement, the unused loop wakeup, explicit pool discard
ownership and watcher teardown.

Fresh Alpine 3.24.1 builds, all three conformance gates, the 17-suite regression,
sanitizer probes, mutation checks, a synthetic upstream rehearsal, release
packaging, target measurements and the ajo-kit/ajo-server consumer harnesses
passed. The engine pin, artifact schema and runtime exports did not change.

This closes the recorded tranche, not the possibility of future defects or a
claim that every historical experiment was re-run. Newly observed work belongs
below with an explicit trigger and acceptance criterion.

## Completed: portable builder (2026-09-13)

[`builder.sh`](../scripts/builder.sh) provisions the locked Alpine 3.24.1
rootfs and 94 APK inputs, validates pinned test262 and runs commands with
read-only source/rootfs mounts and an isolated network. Source paths no longer
require `/mnt/d`; `/root/ajo` remains the dedicated internal output workspace.
[Development](development.md) owns the clean-clone commands and offline reuse.

Online fetch, fresh offline provisioning and cache reuse, the full build,
regression, all conformance gates and packaging passed from a relocated clean
clone. Direct probes verified the mount and network boundaries. The lock fixes
formerly unpinned package revisions, including SQLite 3.53.4 rather than the
historical 3.53.2. Earlier binary and performance measurements remain historical;
this acceptance does not authenticate releases or claim reproducible binaries.

## Implemented foundation

- Parserless runtime and matching compiler; precompiled prelude; sealed
  artifacts with capability and feature evidence.
- Native HTTP/SSE/static, fetch/TLS, filesystem/IPC, SQLite and crypto; ajo-kit
  integration and engine-only ajo-server admin/backup workloads.
- Local runtime/compiler release bundle and consumer staging; module-surface
  pin discipline. Distribution to anonymous consumers is a separate decision.
- Source-audit hardening, server connection budgets and descriptor handling,
  reduced epoll updates, combined static-response sends and fetch body-ownership
  transfer. These are implemented, not remaining optimization tasks.

The initial delivery phases and later measurement queue have historical
closeouts. A completed investigation may have correctly resulted in no code.

## Follow-on work

| Work | State / trigger | Acceptance |
|---|---|---|
| Leak-clean runtime shutdown | Planned from the consolidation sanitizer pass | Reproduce the self-hosted fetch/server retention on the fixed point, identify the owning cycle, and make an identical fixture ASan/LSan-clean without hiding leaks or weakening shutdown |
| Builder/release provenance | Planned; local input receipts do not authenticate a release | Review a concrete provenance contract and stale/split-pair rejection before claiming reproducible or authenticated releases |
| SQLite statement reuse in the kit driver | Measured candidate; needs its own cross-repo slice | App-workload benefit, bounded ownership, exclusive handles, iterator/finalize correctness and unchanged transaction behavior |
| Ed25519 verification latency | Measured candidate; prioritize when authentication traffic makes loop stalls material | Compare a faster verifier or native-pool execution; retain strict vectors, key ownership and bounded work; prove target benefit |
| Shared inotify instance per process | Conditional on the deployed UID/watch-density model | Confirm instance pressure, then preserve dispatch, teardown and watch-loss behavior with fewer descriptors |
| Engine distribution channel | Owner decision at the first external consumer | Choose a channel for the reviewed matching bundle, document provenance and the full consumer workflow; publication requires separate authorization |
| Build-host toolchain experiments | Deferred candidate, not a Bun-runtime migration | Compare ordinary ESM output against real kit artifacts, resolution, source maps and engine acceptance before adoption |
| Parserless test262 admission | New language/app need or vendor change | Metadata-exact admission, written exclusions and zero unexpected outcomes; no mocks or broad skip rules |
| Real upstream-tag update rehearsal | A selected upstream update | Keep vendor-verbatim, rebase narrow patches and run pin/reseal, conformance, sanitizer, consumer and target gates; the existing synthetic rehearsal is not this proof |
| Security residuals | A concrete consumer need or an appropriate linked primitive | Address the limits in security.md without weakening verification or adding disproportionate native machinery |

Team ownership, developer deploy flows, host projections and publishing
`ajo-kit-server` belong to ajo-server, not this runtime. Engine work is pulled
only by a concrete missing capability; it does not replicate that product's
roadmap or introduce Node production parity.

## Do not restart without new evidence

PGO is tooling, not the adopted production build. Reconsider only after a
measured serving win without footprint regression on fresh profiles.

Feature cuts require app scans and integration tests to establish absence;
uncertainty blocks them. Large serialized modules, reserved stacks or static
libraries alone do not justify runtime lifetime machinery.

Keep bytecode read/hash verification. Hash sharing, boot-time mmap, column-atom
caching, fd-indexed dispatch and micro-optimizations previously had insufficient
benefit for the measured workloads. Reopen only on a changed corpus or measured
hot path, not because their old proposals still exist in research notes.

A Bun/JavaScriptCore-to-QuickJS fork, general Node emulation and a permanent
deep VM split are not planned. Builder experiments do not authorize them.
