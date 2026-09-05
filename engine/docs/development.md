# Development

Read [architecture](architecture.md) and the [artifact contract](artifact.md)
first. Public docs describe the product and supported workflow; ignored local
agent notes and research are supplemental and are not needed to navigate a clone.

## Builder contract

Build and runtime tests target Linux x86_64, Alpine 3.24.1 / musl.
Windows is an editing host. A different libc or Alpine version can provide
diagnostic results, but not the canonical binary or performance baseline.

The current scripts are tied to this builder layout; they are **not yet
location-independent**:

| Path | Meaning |
|---|---|
| `/work/ajo-js` | This repository's source, readable from the builder |
| `/root/ajo` | Dedicated disposable build/output workspace |
| `/root/test262` | Clean test262 checkout at the pin in `scripts/test262.should-pass.tsv` |

Use a dedicated disposable builder, not a shared workspace. `build.sh`
replaces `/root/ajo/src`; never put unrelated files there. The path is a
historical layout convention, not a requirement to store source on a slow
Windows mount: a dedicated VM can supply source at that location on native storage.
Portable paths and reproducible provisioning are tracked in the roadmap.

Required packages include `build-base`, `cmake`, `ninja-build`, `git`,
`patch`, `sqlite-dev`, `sqlite-static`, `argon2-dev`, `argon2-static`,
`mbedtls-dev` and `mbedtls-static`. Tests additionally use tools such as
`curl`, `openssl`, `python3`, `sqlite`, `age`, `coreutils`, `nc`, `ip` and
`unshare`; inspect the suite's prerequisite checks. Fetch tests require
permission to create user/network namespaces (`unshare -Urn`). Never bypass
that isolation by setting `AJO_FETCH_NETNS=1` yourself: the suite would configure
its test address in the caller's network namespace. PGO needs matching Clang/LLVM tools and is
optional experimental tooling, not the production build.

Alpine version alone does not lock package revisions. Record the installed
packages, compiler versions, source commit and artifact hashes with a run.
This repository does not yet provide a sealed builder-input lock.

## Build, verify and package

Run inside the prepared builder:

```sh
cd /work/ajo-js
sh scripts/build.sh all
sh scripts/surface.test.sh
sh scripts/regress.sh
sh scripts/gate1.sh
sh scripts/gate2.sh
sh scripts/gate2a.sh
```

`build.sh` profiles are `release`, `static`, `compiler`, `engine`, `test262`
and `all` (default). `engine` builds its precompiler but not the standalone
app compiler. Use `all` for a fresh matching pair and all gate tools.
Outputs and logs remain under `/root/ajo`; the shipped runtime is
`bin/ajo-engine-stripped`, not upstream `qjs`.

After verification, `sh scripts/release.sh` packages the runtime/compiler
pair, `PIN` and `SHA256SUMS` into `dist/ajo-engine-<pin>.tar.gz`.
`AJO_RELEASE_OUTPUT` changes the destination; use an absolute path.
Packaging is local, not publication. Matching embedded pins and checksums
do not prove matching source revisions or publisher authenticity: retain
the build receipt and transfer the reviewed bundle through a trusted channel.
ajo-server owns OCI packaging and verifies/stages that bundle.

## What each check proves

| Check | Scope |
|---|---|
| `surface.test.sh` | The recorded pin matches the runtime-module/export registry |
| `regress.sh` | All registered app-facing host suites, including manifest tampering, HTTP, bindings and lifecycle |
| `gate1.sh` | Patched upstream release runner against `tests.conf` |
| `gate2.sh` | Full-parser test262 against the recorded environment-specific error snapshot |
| `gate2a.sh` | Exact admitted test262 executions sealed and run by the parserless profile; includes manifest tests |
| Target measurements | Rebuilt baseline/candidate size, RSS, latency and density on the intended workload |
| Consumer acceptance | Fresh ajo-kit demo and ajo-server admin/backup artifacts through their own harnesses |

Gate 2A validates its test262 checkout's pin and cleanliness. Gate 2 currently
checks presence, not Git identity; verify the pin yourself before running it.
Full-parser results do not establish parserless conformance. The exact
admission and exclusion ledgers are versioned under `scripts/`.

These commands do **not** automatically run ASan/UBSan, all CMake tests,
consumer acceptance or performance gates. Record those separately when
applicable. Never call a focused probe or a skipped check a complete gate.

## Change discipline

- Keep upstream vendor code verbatim. Patch VM internals only when host code
  cannot implement the requirement; review upstream rebase cost.
- Keep behavior changes separate from mechanical moves. Prefer fewer concepts
  and concrete owners to generic frameworks or compatibility scaffolding.
- Native host code is C11 with explicit resource/JSValue ownership. Shell is
  BusyBox ash (`ash -n`, ShellCheck in `dash` mode), with LF and executable modes.
- Test observable behavior and exact failure reasons. Mutation-check new
  assertions in isolated copies, never by modifying an active shared worktree.
- Rebuild affected targets before tests. Runtime, compiler, artifact or profile
  changes require the applicable full gates and consumer/target checks.
- Review the full diff and changed files before each local commit. Stage only
  the slice; preserve unrelated changes and executable bits on Windows.
- Docs-only slices use link/consistency checks and `git diff --check`; no
  runtime or performance result is implied.
- Publish, push, deploy, update dependencies or change cloud resources only
  with explicit authorization.
