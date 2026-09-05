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

The conditional export selects an implementation at build/resolution time.
Production does not fall back to Node. See [the admin guide](../admin/README.md)
for consumers and [Architecture](../../docs/architecture.md) for runtime ownership.
