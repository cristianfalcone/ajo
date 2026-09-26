# The sealed app artifact

`ajo-engine-compiler` turns an ajo-kit application into a sealed artifact
directory; `ajo-engine` loads nothing else. This document is the format
contract for both sides.

## Input

```
ajo-engine-compiler [--keep-source] [--scan <file>] --input <descriptor.json> --output <outdir>
```

The compiler consumes the staging tree `kit build` emits (`.ajo/compiler.json`,
schema 1): a closed module graph listed in `modules`, the optional `client`
asset directory and the app's declared authority (`env.required`,
`data.required`, `fs.roots`, `ipc.pipes`, `capabilities`). Module paths resolve
inside the descriptor's directory. The descriptor is the build handoff
contract. `kit build` stages it; `kit build --compiler <path>` can also invoke
the compiler. The toolkit and runtime additionally share capability names,
types and the pin.

The artifact's capabilities are the declared grants plus every discovered
`runtime:*` import. Filesystem roots and FIFO declarations are separate
authority checks. Migrations are not part of the descriptor: kit's bundled
registry runs them from ordinary modules.

## What a sealed artifact contains

```
<outdir>/
  manifest.json      the contract below
  chunk-<n>.bin      one precompiled bytecode chunk per module
  client/            hashed static assets (when the descriptor names them)
```

The directory is one unit: deploy all of it, manifest included. A missing or
altered listed file stops the runtime.

Bytecode is QuickJS-NG's, version-bound: the manifest's `engine` value must
equal the runtime's pin (`AJO_ENGINE_PIN`, e.g. `quickjs-ng-0.16.1-bc27-2`)
or the runtime refuses startup. A pin change requires resealing. Vendor tags,
bytecode-affecting configuration and module/export-surface changes require a
pin update; fixes within an existing surface do not automatically change it.

Source text is **stripped by default**: production chunks carry function
names and line/column tables (stack traces stay named and located) but no
source. `--keep-source` produces a source-bearing debug seal. Keep that option
out of production packaging; the format itself does not forbid such a seal.

## manifest.json (schema 4)

| Field | Meaning |
|---|---|
| `schema` | `4` |
| `engine` | the exact engine pin the bytecode was written for |
| `entry` | module name evaluated first |
| `chunks[]` | `{ name, file, sha256 }`: every module, hash of the chunk file |
| `capabilities[]` | declared module grants plus discovered `runtime:*` imports |
| `client` | `null`, or `{ assets: [{ file, sha256 }] }` with every file under `client/` |
| `env` | `{ required: [] }`: variables that must be set and non-empty at startup |
| `data` | `{ required: bool }`: whether the app needs a data root |
| `fs` | `{ roots: [] }`: the only paths `runtime:fs` will ever resolve |
| `ipc` | `{ pipes: [] }`: the only FIFOs `runtime:ipc.writePipe` will open |
| `features` | `{ required, absent, uncertain }`: the feature scan (below) |

## Feature scan

The compiler scans every module's opcodes, globals and imports and
partitions the guardable feature families into `required`, `absent` and
`uncertain` (dynamic access like `globalThis[x]` makes a family uncertain:
honesty over optimism). It prints each uncertainty reason to stderr and,
with `--scan <file>`, writes the per-module evidence to that file, never into
the sealed directory.

| Family | Required when the code uses | Runtime profile |
|---|---|---|
| `array-from-async` | `Array.fromAsync` | supported |
| `atomics-shared-array-buffer` | `Atomics` or `SharedArrayBuffer` | supported |
| `disposable-stack` | `DisposableStack`, `AsyncDisposableStack` or `using` | supported |
| `disposal-symbols` | `Symbol.dispose`, `Symbol.asyncDispose` or `using` | supported |
| `dynamic-code` | `eval` or the `Function` constructor | never |
| `iterator-helpers` | the `Iterator` or `AsyncIterator` global | supported |
| `weakref-finalization-registry` | `WeakRef` or `FinalizationRegistry` | unsupported |

The compiler records requirements even when the production profile does not
support them; it can successfully seal an artifact that cannot run on that
profile. The runtime checks that the three lists cover each family exactly once
and rejects unsupported required features before opening bytecode chunks.
`dynamic-code` is never admitted into the parserless runtime. An `uncertain`
family is recorded, not rejected at load: the scan could not prove the code
avoids it, which is not evidence that it is unused.

## Fail-closed loading

`ajo-engine <artifact-dir> [args...]` refuses startup on missing or
hash-mismatched files, schema or engine-pin mismatch, an unavailable
capability, a required feature outside the profile, an invalid/unavailable
declared filesystem root, a missing required environment variable, an
`AJO_DATA` that does not name a directory, or no `AJO_DATA` when
`data.required` is set. Bytecode chunks are re-hashed at their execution read.
Each refusal names its reason on stderr, for example:

```
[ajo] [error] artifact engine mismatch: expected quickjs-ng-0.16.1-bc27-2
[ajo] [error] artifact requires a data root through AJO_DATA
```

IPC declarations are shape/path-validated at startup; FIFO existence, type
and reader availability are checked when `writePipe` is called. A temporarily
absent pipe does not itself prevent artifact startup; the write fails and the
caller can retry.

Validation precedes entry evaluation, but initialization can still fail after
app effects begin; this is not a transaction over arbitrary startup effects.
Hashes prove consistency, not publisher authenticity or safety of untrusted
bytecode. See the [security model](security.md).
