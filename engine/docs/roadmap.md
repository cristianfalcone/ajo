# Roadmap

This is the current public roadmap. Architecture describes what exists;
this file records unfinished work and the conditions for reopening decisions.
Historical experiments and deployments are evidence, not a claim about a host
that is running today. No release date or external mutation is implied.

## Current priority: repository consolidation

The documentation and code audit includes **overengineering and accumulated
LLM-agent iteration residue**, not just wording or formatting.

1. Preserve historical evidence and inventory the actual source, tests and docs.
2. Make architecture, development, security and artifact contracts usable from
   a clone; remove contradictory current-state narratives and duplicate owners.
3. Review compiler/loader, reactor/bindings, prelude and tooling for speculative
   abstractions, pass-through layers, obsolete compatibility paths, duplicate
   validation/ownership logic, dead scaffolding and source-layout-coupled tests.
4. Triage concrete findings, then implement small separately verified slices.
   Keep necessary authority and lifetime machinery; do not split by line count.
5. Close each finding as fixed, rejected with evidence, or deferred with an
   explicit trigger. Keep coverage gaps visible.

Acceptance: fewer unnecessary concepts and clearer responsibility, with the
same published interfaces and security guarantees; fresh applicable gates,
full diff review and no lost backlog. This audit is **in progress**, not an
assertion that the whole source tree has been cleaned or certified.

The first source review prioritizes correctness before refactoring: HTTP
response ownership across JS getters, malformed test262-artifact cleanup and
atomic Headers replacement. Next are stale paths/source fingerprints in PGO
and rehearsal tools, automatic surface-guard coverage and tests of default
source stripping. Shared artifact predicates, an unused reactor wakeup channel,
pool discard ownership and watcher notification are bounded cleanup candidates.
Native reproductions and applicable gates remain required before closure.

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
| Portable builder and gates | Planned as tooling consolidation; current paths are fixed | A documented clean clone builds and runs gates in a dedicated target environment without private recipes or destructive shared paths |
| Builder/release provenance | Planned; current pin and checksums are not source-revision attestation | Review a concrete provenance contract and stale/split-pair rejection before claiming reproducible or authenticated releases |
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
