# Development

Read [architecture](architecture.md) and the [artifact contract](artifact.md)
first. Public docs describe the product and supported workflow; ignored local
agent notes and research are supplemental and are not needed to navigate a clone.

## Builder contract

Build and runtime tests target Alpine 3.24.2 / musl on Linux x86_64.
The provided builder runs on a Linux x86_64 host with `bwrap`, `python3`,
`git`, `curl`, `tar`, `sha256sum` and standard shell utilities. The kernel must
permit the user and network namespaces used by `bwrap`. The host's Alpine
release and package set do not become build inputs.

[`scripts/builder.lock`](../scripts/builder.lock) pins the Alpine 3.24.2
minirootfs and all 94 APK inputs. After its `ajo.builder.inputs/v1` header
line, each row is `name sha256 size url`, tab-separated: the file name with its
version, its SHA-256, its byte size and its exact Alpine download URL. test262
uses the Git commit in the header line of `scripts/test262.should-pass.tsv`. Prior measurements apply only to their
recorded inputs; rebuilding with a different lock requires fresh verification.

The builder has three operations:

- `fetch STATE`: download and verify the locked files and check out pinned
  test262 into a **new** state directory. This is the online step.
- `prepare STATE`: verify those inputs and the test262 checkout, then install a
  fresh rootfs from exactly the locked APKs, with networking disabled. Record
  the installed packages and compiler version.
- `run STATE COMMAND ...`: check that the state was prepared from the current
  lock and test262 pin, then run the command in a new network namespace. The rootfs and source
  are read-only; the dedicated build workspace remains writable.

`STATE` must be an absolute directory dedicated to this builder and outside the
monorepo checkout; every run mounts the checkout, so the builder refuses a `STATE` inside
it. The internal mount layout is independent of host paths:

| Builder path | Host content |
|---|---|
| `/source` | The monorepo checkout containing `engine/scripts/builder.sh`, mounted read-only; commands start at `/source/engine` |
| `/root/ajo` | `STATE/work`, persistent disposable build outputs and logs |
| `/root/test262` | `STATE/test262`, mounted read-only |
| `/tmp`, `/run` | Temporary files private to each invocation |

Source scripts discover their checkout from their own location. `/mnt/d` is
not required. `build.sh` replaces `/root/ajo/src`; never put unrelated files in
`STATE/work`. The whole checkout is visible at `/source`, including ignored
files; read-only mounting does not hide them. The wrapper provides isolated
loopback networking for the HTTP/fetch suites and sets `AJO_FETCH_NETNS=1`
only after creating the outer network namespace; the fetch suite refuses to run
without it.

Commands acquire an exclusive `STATE/active` directory so concurrent runs cannot
overwrite the workspace. Normal exit releases it; a forced kill can leave the
marker behind. After confirming that no builder command or child still uses
that state, remove only its empty marker with `rmdir "$BUILDER/active"`. The
builder does not guess ownership from a PID or take over automatically.

## Build, verify and package

From a clean clone containing these builder scripts, choose a new state path:

```sh
git clone https://github.com/cristianfalcone/ajo.git
cd ajo/engine
BUILDER="${XDG_CACHE_HOME:-$HOME/.cache}/ajo-builder"
sh scripts/builder.sh fetch "$BUILDER"
sh scripts/builder.sh prepare "$BUILDER"
sh scripts/builder.sh run "$BUILDER" sh -ec '
  sh scripts/build.sh all
  sh scripts/check.sh
  sh scripts/release.sh
'
```

`check.sh` runs the first six checks under "What each check proves", in order.
`build.sh` applies the patch stack with zero fuzz and fails on any hunk that
does not match exactly. Its profiles are `release`, `compiler`, `engine`,
`test262`, `all` (default, all four) and `static`, the upstream static `qjs`
for size comparison, built only on request. `engine` compiles the prelude with
the release profile's `qjsc` but does not build the standalone app compiler.
Use `all` for a fresh matching pair and all gate tools. The shipped runtime is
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
`release.sh` packages the runtime/compiler pair, `PIN`, ISC/third-party notices
and `SHA256SUMS` into
`STATE/work/dist/ajo-engine-<pin>.tar.gz`. A different destination must be
writable inside the sandbox; use `env AJO_RELEASE_OUTPUT=/root/ajo/other`
before the command. Direct `release.sh` use outside the
wrapper retains its checkout `dist/` default.

Each run writes a receipt under `STATE/receipts/run.*`, which the sandbox never
mounts, so a command can neither read nor rewrite it: the lock, installed package
inventory, compiler version, source commit/status and scoped source fingerprint,
test262 pin, command arguments and exit status. The source fingerprint covers
`src`, `runtime`, `scripts`, `tests`, `patches`, `vendor/quickjs` and
`vendor/tweetnacl`, including names, modes, link targets and file contents.
Keep the logs and artifact hashes alongside that receipt. These records describe local inputs and results;
they do not authenticate a publisher or prove reproducible binaries. Packaging
is local. ajo-server owns OCI packaging and consumer staging.

## Native npm packages

The paired release is the input to two packages, `ajo-engine` and
`ajo-engine-compiler`. Both ship Linux x64 static PIE executables. The compiler
uses the same musl static link model as the runtime; no dynamic musl loader is
required on a glibc build host. Neither package has lifecycle scripts, a
JavaScript launcher, a downloader or runtime npm dependencies.

After the native gates finish, use Python 3 and **npm 12** on the development
host to prepare the exact tarballs (the npm JSON interface is versioned):

```sh
python3 scripts/npm.py \
  "$BUILDER/work/dist/ajo-engine-quickjs-ng-0.16.1-bc27-2.tar.gz" \
  "$BUILDER/receipts/run.RECEIPT" \
  "$PWD/dist/npm-0.2.0"
```

Replace `run.RECEIPT` with the successful builder receipt printed by the run;
the output directory must be new. The pack command checks the current scoped
source fingerprint/commit and builder lock, reads only the expected regular
release members, checks every hash, and rejects a dynamic loader, a shared
library dependency or a different CPU architecture. It then uses `npm pack
--ignore-scripts` and checks that each resulting `.tgz` holds exactly the staged
files, with an executable `bin/` entry. It does not rebuild, reserve a name or
publish anything.

Each package contains one executable, PIN, checksums, metadata, README, the ISC
license, applicable third-party notices and `PROVENANCE.json`; `ajo-engine` also
ships `LLMs.md`, the rules for App authors and their agents. `scripts/npm.py`
rejects a receipt with a non-empty `source-status`; commit changes under `engine/`
before running the release build. Source/lock/archive hashes are local provenance, not a signed
publisher identity or proof of reproducible builds. A successful arbitrary
builder command alone does not establish native gate coverage: retain the full
build and gate logs with the receipt used for release review.

`tests/npm.py` exercises release rejection, the static-ELF boundary, each
package's third-party notice and the `LLMs.md` only the runtime ships, with
`npm pack` faked; `check.sh` runs it. Real npm/pnpm install tests and native
execution on each claimed platform remain release checks. Do not count an
OS/CPU override as an execution test on that platform. The package's public
README owns the verified platform matrix. The own-code and linked-component inventory is in
[THIRD_PARTY.md](../THIRD_PARTY.md); do not infer licenses from aggregate APK
metadata when changing a dependency or link recipe.

Publication is a separate authorized step: review `packages.json` and publish
those exact `.tgz` files with npm, then verify both registry integrity values and
install the pair anonymously. Use matching package versions; `PIN` remains the
bytecode/runtime contract and does not uniquely identify a compiled binary.
No change to that contract is implied by adding an npm distribution.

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

Do not copy `rootfs`, `work`, `receipts`, `test262-pin` or `prepared` when
preparing a fresh state. A partial or failed preparation requires a fresh state; the command
refuses to reuse its rootfs. A changed lock requires matching inputs and a new
identity. If a pinned file disappears from its mirror, `fetch` fails; it never
substitutes a newer package. Retain verified inputs for later offline builds.
Refreshing the lock is a reviewed dependency change, followed by fresh
provisioning and the applicable gates; it is not part of an ordinary build.

The default wrapper supports the standard build, regression, conformance and
packaging commands above. `scripts/corpus.sh <new-directory>` reseals the
`packages/demo` and `packages/admin` staging graphs with the built compiler and
records smaps attribution, reconciled against `smaps_rollup`, at ready, first
SSR, fifty SSR and idle settle for three runs of each. It needs the monorepo
descriptors and admin fixtures (`AJO_DEMO_DESCRIPTOR`, `AJO_ADMIN_DESCRIPTOR`,
`AJO_ADMIN_FIXTURES`) and a writable `/ajo`, which this wrapper does not
provide; consumer harnesses have the same needs. Run them in a separately
prepared dedicated environment.

## What each check proves

| Check | Scope |
|---|---|
| `tests/builder.py` | Input rejection, state ownership, tree identity and receipt behavior with isolated fixtures; real sandbox acceptance is separate |
| `tests/npm.py` | Release member, checksum, pin and static-ELF rejection for the npm packer, and the notice and guide each package ships |
| `surface.test.sh` | The recorded pin matches the runtime-module/export registry |
| `*.test.sh` suites | All registered app-facing host suites, including the expected-output fixtures, manifest tampering, HTTP, bindings and lifecycle |
| `upstream.sh` | Patched upstream release runner against `tests.conf`, then the full-parser test262 run against the recorded environment-specific error snapshot |
| `gate2a.sh` | Exact admitted test262 executions sealed and run by the parserless profile; includes manifest tests |
| Target measurements | Rebuilt baseline/candidate size, RSS, latency and density on the intended workload |
| Consumer acceptance | Fresh ajo-kit demo and ajo-server admin/backup artifacts through their own harnesses |

The suites source `scripts/harness.sh` for the built pair, a private temporary
directory, child cleanup, the shared assertions and the descriptor helpers:
the compiler accepts only a descriptor, so `seal` copies fixtures into a
temporary module directory and compiles them through one. Fixtures live in
`tests/fixtures/<subject>/`. `fixtures.test.sh` seals each `<name>.js` that
has a `<name>.out` with the other `.js` files of its subject, runs it with the
variables in an optional `<name>.env`, and requires exactly that stdout and an
empty stderr. The other suites own fixtures that need roots, pipes, arguments
or a peer process.

`upstream.sh`, `gate2a.sh` and the builder share the manifest-pin and
clean-checkout validation in `scripts/test262.sh`. Gate 2A also runs its
identity rejection tests before the compiler/runner self-tests. Full-parser
results do not establish parserless conformance. The exact admission and
exclusion ledgers are versioned under `scripts/`: a header line (the admission
ledger's carries the test262 pin), then one tab-separated row per admitted
execution or exclusion, with the exclusion reason last.

These commands do **not** automatically run ASan/UBSan, all CMake tests,
consumer acceptance or performance gates. Record those separately when
applicable. Never call a focused probe or a skipped check a complete gate.

## Change discipline

- Keep upstream vendor code verbatim. Patch VM internals only when host code
  cannot implement the requirement; review upstream rebase cost.
- Keep behavior changes separate from mechanical moves. Prefer fewer concepts
  and concrete owners to generic frameworks or compatibility scaffolding.
- Native host code is C11 with explicit resource/JSValue ownership.
- Shell is BusyBox ash (`ash -n`, ShellCheck in `dash` mode), with LF and
  executable modes: no arrays, `[[ ]]`, process substitution, `source`,
  `function` or `eval`. Propagate failures explicitly (`cmd | other || fail`
  checks only the last command), quote expansions unless splitting is intended,
  and report errors as `[ajo] [error] ` on stderr with a non-zero exit.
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
