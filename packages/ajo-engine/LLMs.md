# ajo-engine LLM Instructions

`ajo-engine` runs an Ajo Kit App in production: one small Linux process that executes a sealed artifact of precompiled QuickJS-NG bytecode. Node hosts development, builds and tests only, so code that works under `kit dev` can still fail on the engine. This file holds the rules for App authors; [README.md](./README.md) holds installation and the verified platforms, and the [engine docs](https://ajo.dev/docs/engine) hold the full reference.

## Rules

| Topic | Rule |
|-------|------|
| **Contract** | Write against Kit's APIs, not Node's. Kit maps its server, database and platform helpers onto the engine's `runtime:*` modules; an App rarely imports those directly |
| **Node APIs** | There are none. `kit build` rejects `node:*` builtins. `process`, `Buffer`, `Blob`, `FormData`, streams, `navigator` and a global `crypto` do not exist, and nothing checks for them before the code runs. Use `env()`, `randomUUID()`, `sha256Hex()` and the other helpers from `ajo-kit/platform` |
| **Dependencies** | An npm package runs only when it is plain JavaScript without Node APIs, native add-ons or dynamic code. Kit bundles it into the sealed module graph; the runtime resolves no packages |
| **Dynamic code** | The runtime has no parser: `eval` and the `Function` constructor never run, so libraries that compile templates or validators at runtime fail. `WeakRef` and `FinalizationRegistry` are outside the profile. The compiler records the uses it finds and the runtime refuses such an artifact at startup |
| **Globals** | Only `fetch`, `Headers`, `Response`, `AbortController`, `AbortSignal`, `URL`, `URLSearchParams`, `TextEncoder`, `TextDecoder` (UTF-8), `Intl`, `setTimeout`, `setInterval`, `clearTimeout`, `clearInterval`, `queueMicrotask`, `performance.now()` and `console`, beside the language built-ins |
| **fetch** | Buffers the response by default. With `{ stream: true }`, iterate `response.body` with `for await` for byte chunks, or drain it once with a body method. Both modes enforce the total body limit and deadline. If `Content-Length` declares a response body larger than `maxBody`, `fetch()` rejects with `EBODYLIMIT` at the headers. Breaking from iteration closes the connection. An abandoned body closes at the deadline. Every hop refuses non-global destinations, including loopback and private addresses. Declare `"net": true` in `package.json#kit.engine` for `runtime:net` (a plugin such as `ajo-kit-mail` can declare it for you). Without the capability, `fetch` throws on first use |
| **Intl** | `DateTimeFormat` and `RelativeTimeFormat` in en-US and UTC only. An unsupported locale, option, time zone or unit throws instead of approximating |
| **CPU** | One JavaScript thread and no JIT: good for Apps that wait on I/O, bad for CPU-heavy work (image or PDF processing, large transforms, long loops), which blocks every request. SQLite queries and signature checks are synchronous too, so keep queries indexed and small |
| **Errors** | An unhandled promise rejection ends the process. Await or catch every promise, including fire-and-forget work |
| **Files** | Filesystem and SQLite access only beneath the roots declared in `package.json#kit.engine.fs.roots`; `AJO_DATA` must name a directory inside one (for example `/ajo/data`), and setting it alone grants nothing. There is no process execution |
| **Startup** | The runtime refuses to start on a missing or altered artifact file, an engine pin mismatch, a missing required environment variable or data root, or a required unsupported feature. It names the reason in one `[ajo] [error]` line on stderr: fix that cause, do not retry |
| **Pair** | Install `ajo-engine` and `ajo-engine-compiler` at the same exact version and reseal after changing it. The runtime loads only bytecode written for its own pin (the `PIN` file) |
| **Platform** | Both packages declare Linux x64 and claim no other platform; README.md lists the verified hosts. Sealing and running need a Linux x64 host |

## Where to read more

- [Runtime surface](https://ajo.dev/docs/engine/runtime): every `runtime:*` module, global and limit.
- [The artifact](https://ajo.dev/docs/engine/artifact): the manifest, feature evidence and fail-closed loading.
- [Security model](https://ajo.dev/docs/engine/security): what the engine enforces and its residuals.
- [Build and configuration](https://ajo.dev/docs/kit/build): `kit build`, the engine descriptor and its declarations.
