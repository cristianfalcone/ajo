# admin-host

The admin's small host interface. This package is bundled into the admin; it is
not a separately deployed workload.

| Export condition | Implementation | Purpose |
| --- | --- | --- |
| ajo | [src/ajo.js](src/ajo.js) | runtime:app, runtime:fs and runtime:ipc |
| default | [src/node.js](src/node.js) | Development and tests on Node |
| types | [src/index.d.ts](src/index.d.ts) | Declared consumer contract |

The interface includes bounded file reads, file state, directory watches,
atomic writes, pipe writes and process/environment information. The engine
enforces the artifact's declared capabilities. Its application environment is
immutable; env.set is a development convenience and throws in the engine adapter.

Keep engine and Node behavior aligned where the contract is shared. Any
intentional difference belongs in the declaration and its consuming tests.
The declaration file alone does not prove that both implementations conform.

The upload receiver uses a small binary filesystem contract:

- `readBytes(path, offset, length)` reads a bounded window, at most 8 MiB.
- `writeBytesCreate(path, bytes)` exclusively creates a regular 0600 file and
  synchronizes the file and parent directory. A collision preserves the old file.
- `makeDirectory(path)` creates one 0700 directory and refuses an existing path.
- `listDirectory(path)` returns sorted leaf names, refusing more than 4096 entries.
- `removeFile(path)` removes a regular file and synchronizes its parent; it refuses
  missing paths, directories and symlinks.
- `sha256Files([{path, size}, ...])` checks exact lengths and hashes the ordered
  bytes in 64 KiB windows, without assembling the artifact in memory.

Filesystem errors do not promise Node errno codes. The engine enforces its
capability roots; relative symlinks inside a root may be readable. Exclusive
creation and regular-file removal have their own stricter leaf behavior.
These primitives do not own upload state, quotas, authentication or crash
reconciliation; the admin receiver does.

The conditional export selects an implementation at build/resolution time.
Production does not fall back to Node. See [the admin guide](../admin/README.md)
for consumers and [Architecture](../../docs/architecture.md) for runtime ownership.
