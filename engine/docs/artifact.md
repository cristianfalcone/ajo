# The sealed app artifact

`ajo-engine-compiler` turns an ajo-kit application into a sealed artifact
directory; `ajo-engine` loads nothing else. This document is the format
contract for both sides.

## Two ways in

```
ajo-engine-compiler [--keep-source] <entry.js> <outdir>
ajo-engine-compiler [--keep-source] --input <descriptor.json> --output <outdir>
```

Direct mode compiles a single ESM entry and its static graph. Descriptor mode
consumes the staging tree `kit build` emits (`.ajo/compiler.json`, schema 1):
a closed module graph with the client assets, compiled migrations and the
app's declared authority. The descriptor is the build handoff contract.
`kit build` stages it; `kit build --compiler <path>` can also invoke the compiler.
The toolkit and runtime additionally share capability names, types and the pin.

Direct mode is a development/test convenience: it grants every known runtime
module. Descriptor mode retains explicit capability declarations and adds
discovered imports. Filesystem roots and FIFO declarations are separate
authority checks in both modes; broad module grants do not bypass them.

## What a sealed artifact contains

```
<outdir>/
  manifest.json      the contract below
  chunk-<n>.bin      one precompiled bytecode chunk per module
  client/            hashed static assets (when the descriptor names them)
  scan.json          the full per-module feature-evidence sidecar
```

Bytecode is QuickJS-NG's, version-bound: the manifest's `engine` value must
equal the runtime's pin (`AJO_ENGINE_PIN`, e.g. `quickjs-ng-0.16.1-bc27`)
or the runtime refuses startup. A pin change requires resealing. Vendor tags,
bytecode-affecting configuration and module/export-surface changes require a
pin update; fixes within an existing surface do not automatically change it.

Source text is **stripped by default**: production chunks carry function
names and line/column tables (stack traces stay named and located) but no
source. `--keep-source` produces a source-bearing debug seal. Keep that option
out of production packaging; the format itself does not forbid such a seal.

## manifest.json (schema 3)

| Field | Meaning |
|---|---|
| `schema` | `3` |
| `engine` | the exact engine pin the bytecode was written for |
| `entry` | module name evaluated first |
| `chunks[]` | `{ name, file, sha256 }` — every module, hash of the chunk file |
| `capabilities[]` | declared module grants plus discovered `runtime:*` imports; all known modules in direct mode |
| `client` | `null`, or `{ root, assets: [{ file, size, sha256 }] }` |
| `env` | `{ required: [], optional: [] }` — the app's declared environment |
| `data` | `{ required: bool }` — whether the app needs a writable data root |
| `fs` | `{ roots: [] }` — the only paths `runtime:fs` will ever resolve |
| `ipc` | `{ pipes: [] }` — the only FIFOs `runtime:ipc.writePipe` will open |
| `migrations[]` | `{ name, module }` — compiled migration registry, in order |
| `evidence` | the feature scan (below) |

## Feature evidence

The compiler scans every module's opcodes, globals and imports and
partitions the guardable feature families into `required`, `absent` and
`uncertain` (dynamic access like `globalThis[x]` makes a family uncertain —
honesty over optimism). The manifest carries the aggregate; `scan.json`
(hash-pinned by `evidence.sidecar`) carries the per-module detail. The compiler
records requirements even when the production profile does not support them;
it can successfully seal an artifact that cannot run on that profile. The
runtime rejects unsupported required features before opening bytecode chunks.
`dynamic-code` is never admitted into the parserless runtime.

## Fail-closed loading

`ajo-engine <artifact>` refuses startup on missing or hash-mismatched files,
schema or engine-pin mismatch, an unavailable capability, a required feature
outside the profile, an invalid/unavailable declared filesystem root, a missing
required environment variable, or an unavailable data root (`AJO_DATA`) when
`data.required` is set. Bytecode chunks are re-hashed at their execution read.

IPC declarations are shape/path-validated at startup; FIFO existence, type
and reader availability are checked when `writePipe` is called. A temporarily
absent pipe does not itself prevent artifact startup.

Validation precedes entry evaluation, but initialization can still fail after
app effects begin; this is not a transaction over arbitrary startup effects.
Hashes prove consistency, not publisher authenticity or safety of untrusted
bytecode. See the [security model](security.md).
