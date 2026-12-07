# Security model

The runtime executes **trusted, precompiled bytecode** from a controlled build
and deployment pipeline. Hashes detect mismatches; they do not authenticate an
untrusted publisher, make arbitrary QuickJS bytecode safe, or provide a native
memory-safety sandbox. Rootless container isolation and host policy belong to
ajo-server and remain necessary. Seal artifacts in a pipeline you control and
deploy them through it; an artifact whose hashes verify is consistent, not safe.

## Enforced interfaces

- **Artifacts:** exact schema and engine pin, declared capabilities, bounded
  metadata, feature states and verified files. Bytecode chunks are hashed
  again at the read used for execution; client assets are hash-checked at
  startup only. Missing required environment or data roots reject startup.
  See the [format contract](artifact.md).
- **Filesystem:** declared roots are validated and opened once at startup.
  Native path-taking operations enforce their authority. `openat2` confinement
  has a realpath fallback that also checks the opened object. Static serving
  additionally permits the app's own artifact root, without granting it as
  general filesystem or SQLite authority; `files()` proves its root once and
  each request opens beneath it. `files()` serves any regular file beneath an
  authorized root, listed in the manifest or not.
- **SQLite:** declared-root checks, no-follow final opens, in-memory temporary
  storage and an authorizer blocking caller-path attachment, `VACUUM INTO`,
  directory overrides and extension loading. Connections start with
  `synchronous=FULL`; this default is not an assertion that application code
  cannot choose a different synchronous mode. Backup has exclusive output
  creation and durability handling.
- **Outbound network:** native post-resolution destination policy applies on
  every request/redirect hop. Non-global destinations are refused; framing and
  hop-by-hop request headers are transport-owned. TLS verifies peers using
  the configured CA store. In both fetch modes, `maxBody` bounds the total
  decoded bytes (8 MiB by default). If `Content-Length` declares a response
  body above that limit, `fetch()` rejects with `EBODYLIMIT` at the headers.
  The native `timeoutMs` deadline covers the whole exchange (300,000 ms by
  default), including pauses between reads. Aborting or returning from the
  body iterator closes the connection. The deadline closes an abandoned
  stream. If supplied, its signal retains the listener until it aborts or is collected.
  An error during a pause is delivered once, on the next read.
- **HTTP and lifecycle:** bounded request/response handling (head size and
  header count), host-owned response framing (only the host writes
  `Content-Length`, `Transfer-Encoding` and `Connection`), connection budgets,
  descriptor-exhaustion handling and stale-event protection. SSE has its own
  lifetime. Unhandled rejections fail the process; shutdown is deadline-bounded.
- **IPC:** exact declared FIFO path, nonblocking/no-follow open, FIFO check and
  one bounded atomic write. There is no process-execution capability.
- **Backup primitives:** streaming age encryption and page deltas bound to the
  entire parent file's hash. The coordinator owns publication, retention,
  remote verification and recovery policy; engine primitives do not prove
  complete off-host recoverability.

## Deliberate limits and residuals

SQLite receives a validated pathname, not an already-open database descriptor.
The validation/open rename race at an app-controlled leaf remains a documented
residual; no custom SQLite VFS is implemented. Do not describe that path as a
race-free guarantee or as equivalent to the descriptor-based filesystem path.

Ed25519 verification rejects invalid encodings/signatures, but public-key
validation does not perform a full curve-membership check. Some unusable keys
can be registered and will fail verification. Do not weaken strict verification
or introduce handwritten curve arithmetic merely to close that validation gap.

The parserless profile is not all of ECMAScript plus browser APIs. Unsupported
dynamic-code use rejects; feature-scan uncertainty is not evidence of absence.
Intl and fetch are bounded subsets, not standards-compliance claims.

Release packages carry checksums and a provenance record of their build
inputs. These local records do not authenticate a publisher or prove
reproducible builds; a reviewed provenance contract is future work in the
[roadmap](roadmap.md).

The suite contains test-only networking arrangements; they must not become an
app-controlled production policy bypass. Local tests do not authorize touching
real hosts or accounts.

## Reviewing changes

Trace hostile input through its final native operation, including ownership,
failure cleanup, output publication, quotas and shutdown. Reproduce a finding
before fixing it; pin the exact refusal and mutation-test the new assertion.
Run the applicable [verification gates](development.md), review again, and
record any residual explicitly. Neither a historical audit nor green tests
constitute a permanent security certification.
