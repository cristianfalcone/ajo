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
app's declared authority. The descriptor is the only coupling between the kit
and the compiler — the kit never invokes engine binaries.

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
or the runtime refuses startup. Every engine upgrade implies resealing.

Source text is **stripped by default**: production chunks carry function
names and line/column tables (stack traces stay named and located) but no
source. `--keep-source` produces a debug seal; it never ships.

## manifest.json (schema 3)

| Field | Meaning |
|---|---|
| `schema` | `3` |
| `engine` | the exact engine pin the bytecode was written for |
| `entry` | module name evaluated first |
| `chunks[]` | `{ name, file, sha256 }` — every module, hash of the chunk file |
| `capabilities[]` | the union of `runtime:*` modules the graph imports |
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
(hash-pinned by `evidence.sidecar`) carries the per-module detail. A family
the runtime profile does not support is rejected at seal time when required,
and at load time if the manifest claims it — `dynamic-code` is never
admitted into the parserless runtime.

## Fail-closed loading

`ajo-engine <artifact>` refuses startup on any of: missing or hash-mismatched
chunk, schema or engine-pin mismatch, a capability the runtime does not
provide, a required feature outside the profile, a declared `fs` root or
`ipc` pipe that does not exist or cannot be resolved, a missing required
environment variable, or a missing data root (`AJO_DATA`) when `data.required`
is set. There is no partial boot: the artifact runs whole or not at all.
