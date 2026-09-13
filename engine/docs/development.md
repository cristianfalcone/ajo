# Development

Read [architecture](architecture.md) and the [artifact contract](artifact.md)
first. Public docs describe the product and supported workflow; ignored local
agent notes and research are supplemental and are not needed to navigate a clone.

## Builder contract

Build and runtime tests target Alpine 3.24.1 / musl on Linux x86_64.
The provided builder runs on a Linux x86_64 host with `bwrap`, `python3`,
`git`, `curl`, `tar`, `sha256sum` and standard shell utilities. The kernel must
permit the user and network namespaces used by `bwrap`. The host's Alpine
release and package set do not become build inputs.

Builder acceptance passed on 2026-09-13 from a relocated clean clone: online
fetch, offline provisioning and cache reuse, full build, regression, conformance
and packaging. Direct probes confirmed read-only mounts, a cleared host
environment and isolated networking with usable loopback.

[`scripts/builder.lock`](../scripts/builder.lock) pins the Alpine 3.24.1
minirootfs and all 94 APK inputs by filename/version, SHA-256, byte size and
exact Alpine download URL. test262 comes from its Git commit recorded in
`scripts/test262.should-pass.tsv`. Package revisions were previously unpinned;
this lock includes SQLite 3.53.4, whereas the historical builder used 3.53.2.
Prior binary hashes and performance measurements do not describe this input set.

The builder has three operations:

- `fetch STATE`: download and verify the locked files and check out pinned
  test262 into a **new** state directory. This is the online step.
- `prepare STATE`: verify those inputs and install a fresh rootfs using local
  APKs, with networking disabled. Record the installed packages, compiler
  version and rootfs fingerprint.
- `run STATE COMMAND ...`: recheck inputs, test262 and the rootfs fingerprint,
  then run the command in a new network namespace. The rootfs and source are
  read-only; the dedicated build workspace remains writable.

`STATE` must be an absolute directory dedicated to this builder, preferably
outside the checkout. The internal mount layout is independent of host paths:

| Builder path | Host content |
|---|---|
| `/source` | The checkout containing `builder.sh`, mounted read-only; commands start here |
| `/root/ajo` | `STATE/work`, persistent disposable build outputs and logs |
| `/root/test262` | `STATE/test262`, mounted read-only |
| `/tmp`, `/run` | Temporary files private to each invocation |

Source scripts discover their checkout from their own location. `/mnt/d` is
not required. `build.sh` replaces `/root/ajo/src`; never put unrelated files in
`STATE/work`. The whole checkout is visible at `/source`, including ignored
files; read-only mounting does not hide them. The wrapper provides isolated
loopback networking for the HTTP/fetch suites and sets `AJO_FETCH_NETNS=1`
only after creating the outer network namespace.

Commands acquire an exclusive `STATE/active` directory so concurrent runs cannot
overwrite the workspace. Normal exit releases it; a forced kill can leave the
marker behind. After confirming that no builder command or child still uses
that state, remove only its empty marker with `rmdir "$BUILDER/active"`. The
builder does not guess ownership from a PID or take over automatically.

## Build, verify and package

From a clean clone containing these builder scripts, choose a new state path:

```sh
git clone https://github.com/cristianfalcone/ajo-js.git
cd ajo-js
BUILDER="$(dirname "$PWD")/ajo-builder"
sh scripts/builder.sh fetch "$BUILDER"
sh scripts/builder.sh prepare "$BUILDER"
sh scripts/builder.sh run "$BUILDER" sh -ec '
  python3 tests/builder.py
  sh scripts/build.sh all
  sh scripts/regress.sh
  sh scripts/gate1.sh
  sh scripts/gate2.sh
  sh scripts/gate2a.sh
  sh scripts/release.sh
'
```

`regress.sh` includes the surface check. `build.sh` profiles are `release`,
`static`, `compiler`, `engine`, `test262` and `all` (default). `engine` builds
its precompiler but not the standalone app compiler. Use `all` for a fresh
matching pair and all gate tools. The shipped runtime is
`STATE/work/bin/ajo-engine-stripped`.

Inside Flatpak, invoke the same command on the host, using absolute paths
visible there. For example, after setting `BUILDER` as above:

```sh
flatpak-spawn --host sh "$PWD/scripts/builder.sh" fetch "$BUILDER"
flatpak-spawn --host sh "$PWD/scripts/builder.sh" prepare "$BUILDER"
flatpak-spawn --host sh "$PWD/scripts/builder.sh" run "$BUILDER" sh scripts/build.sh all
```

Apply that prefix to each subsequent builder invocation. This enters the same
disposable sandbox; build commands still execute against its Alpine inputs.

The wrapper sets `AJO_RELEASE_OUTPUT=/root/ajo/dist`. After successful gates,
`release.sh` packages the runtime/compiler pair, `PIN` and `SHA256SUMS` into
`STATE/work/dist/ajo-engine-<pin>.tar.gz`. A different destination must be
writable inside the sandbox; use `env AJO_RELEASE_OUTPUT=/root/ajo/other`
before the command. Direct `release.sh` use outside the
wrapper retains its checkout `dist/` default.

Each run writes a receipt under `STATE/work/run.*`: the lock, installed package
inventory, compiler version, source commit/status and scoped source fingerprint,
test262 pin, command arguments and exit status. The source fingerprint covers
`src`, `runtime`, `scripts`, `tests`, `patches`, `vendor/quickjs` and
`vendor/tweetnacl`, including names, modes, link targets and file contents.
Keep the logs and artifact hashes alongside that receipt. These records describe local inputs and results;
they do not authenticate a publisher or prove reproducible binaries. Packaging
is local. ajo-server owns OCI packaging and consumer staging.

## Reuse inputs offline

Keep `STATE/inputs`, `STATE/test262` and `STATE/identity` together. They can be
copied to another new state directory to prepare a fresh builder without
network access:

```sh
OFFLINE="$(dirname "$BUILDER")/ajo-builder-offline"
mkdir "$OFFLINE"
cp "$BUILDER/identity" "$OFFLINE/identity"
cp -R "$BUILDER/inputs" "$BUILDER/test262" "$OFFLINE/"
sh scripts/builder.sh prepare "$OFFLINE"
```

Do not copy `rootfs`, `work`, `prepared` or `rootfs.sha256` when preparing a
fresh state. A partial or failed preparation requires a fresh state; the command
refuses to reuse its rootfs. A changed lock requires matching inputs and a new
identity. If a pinned file disappears from its mirror, `fetch` fails; it never
substitutes a newer package. Retain verified inputs for later offline builds.
Refreshing the lock is a reviewed dependency change, followed by fresh
provisioning and the applicable gates; it is not part of an ordinary build.

The default wrapper supports the standard build, regression, conformance and
packaging commands above. PGO, corpus measurements, consumer harnesses and the
upstream rehearsal need additional prepared inputs and mounts. Their `AJO_*`
path overrides remain available, but sibling repositories are not mounted by
this wrapper. PGO also needs matching Clang/LLVM tools absent from this lock.
Use a separately prepared dedicated environment for those optional workflows.

## What each check proves

| Check | Scope |
|---|---|
| `tests/builder.py` | Input rejection, state ownership, tree identity and receipt behavior with isolated fixtures; real sandbox acceptance is separate |
| `surface.test.sh` | The recorded pin matches the runtime-module/export registry |
| `regress.sh` | All registered app-facing host suites, including manifest tampering, HTTP, bindings and lifecycle |
| `gate1.sh` | Patched upstream release runner against `tests.conf` |
| `gate2.sh` | Full-parser test262 against the recorded environment-specific error snapshot |
| `gate2a.sh` | Exact admitted test262 executions sealed and run by the parserless profile; includes manifest tests |
| Target measurements | Rebuilt baseline/candidate size, RSS, latency and density on the intended workload |
| Consumer acceptance | Fresh ajo-kit demo and ajo-server admin/backup artifacts through their own harnesses |

Gates 2 and 2A share the manifest-pin and clean-checkout validation in
`scripts/test262.sh`. Gate 2A also runs its identity rejection tests before the
compiler/runner self-tests. Full-parser results do not establish parserless
conformance. The exact admission and exclusion ledgers are versioned under
`scripts/`.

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
  the slice; preserve unrelated changes and executable bits across filesystems.
- Docs-only slices use link/consistency checks and `git diff --check`; no
  runtime or performance result is implied.
- Publish, push, deploy, update dependencies or change cloud resources only
  with explicit authorization.
