import { Cards, H2, Note, Table } from '../../../docs/ui'

export default () => (
  <>
    <p>
      Ajo Engine reduces your app’s blast radius by running only verified bytecode, exposing only declared capabilities,
      and checking permissions on every native call. At the same time, it is <strong>not</strong> a sandbox for running
      untrusted third-party code. Here is the exact line between what the engine protects and what belongs to the host
      around it.
    </p>

    <H2 id="trust">Trust model</H2>
    <p>
      Ajo Engine assumes you are running <strong>trusted bytecode compiled by your own pipeline</strong>. From that
      follow four clear boundaries:
    </p>
    <ul>
      <li>Manifest SHA-256 hashes prove files match their manifest, not who published them.</li>
      <li>Bytecode validation does not make hostile QuickJS bytecode safe to run.</li>
      <li>The engine is not a memory-safety sandbox against malicious native inputs.</li>
      <li>OS and container isolation belong to <a href="/technology/server">Ajo Server</a> (or your container runtime) around the engine.</li>
    </ul>
    <Note kind="caution" title="Only execute artifacts you sealed yourself">
      <p>
        Passing hash verification only means an artifact is intact. Never run an artifact from an untrusted source.
      </p>
    </Note>

    <H2 id="enforced">What the engine enforces</H2>
    <Table
      head={['Boundary', 'Protection in place']}
      rows={[
        ['Artifacts', 'Exact schema 4 and engine pin, bounded metadata, feature checks, and SHA-256 verification (chunks are re-hashed right before execution; client assets at startup). Missing required env vars or data roots abort boot.'],
        ['Filesystem', <>Declared roots are opened once at boot; every native call confines paths via <code>openat2</code> (with realpath fallback). Static serving may also read the artifact directory without exposing it to <code>runtime:fs</code> or SQLite.</>],
        ['SQLite', <>Confined to declared roots with no-follow opens, in-memory temp storage, and an authorizer blocking <code>ATTACH</code>, <code>VACUUM INTO</code>, directory overrides, and extensions. Opens with <code>synchronous=FULL</code>; online backups create exclusive durable files.</>],
        ['Outbound network', 'Post-DNS destination policy blocks loopback and private IPs on every request and redirect hop; TLS verifies peers against the CA store; native timers enforce deadlines.'],
        ['HTTP & lifecycle', <>Strict header/body/connection budgets, engine-owned framing headers (<code>Content-Length</code>, <code>Transfer-Encoding</code>, <code>Connection</code>), bounded SSE lifetimes, fail-fast unhandled rejections, and deadline-bounded shutdown.</>],
        ['IPC', 'Exact declared FIFO path, nonblocking no-follow open, FIFO type check, and atomic write. No process spawning exists.'],
        ['Backup primitives', 'Streaming age file encryption and SQLite page deltas bound to the full parent file hash. (Retention, remote storage, and recovery drills belong to the backup coordinator.)'],
      ]}
    />

    <H2 id="residuals">Known limits and residuals</H2>
    <p>We document known technical residuals openly so nobody overstates what the engine guarantees:</p>
    <Table
      head={['Area', 'Known limit']}
      rows={[
        ['SQLite open race', 'SQLite opens a validated pathname rather than a pre-opened file descriptor (no custom SQLite VFS yet), so a rename race on a leaf the app itself controls remains theoretically possible.'],
        ['Ed25519 public keys', 'Invalid encodings and bad signatures are rejected, but registration does not run a full curve-membership check (unusable keys simply fail later at verification).'],
        ['Language & web subsets', 'Parserless JS rejects eval/Function and WeakRef/FinalizationRegistry; Intl and fetch are intentional subsets, not full web-standard parity.'],
        ['Release provenance', 'npm packages carry SHA256SUMS and PROVENANCE.json of build inputs, which do not yet authenticate a publisher or prove reproducible builds.'],
      ]}
    />

    <Cards items={[
      ['/technology/engine/artifact', 'The artifact', 'Startup checks, manifest fields, and feature scanning.'],
      ['/technology/engine/runtime', 'Runtime surface', 'All seven runtime:* modules, globals, and size bounds.'],
      ['/technology/server/host', 'The host', 'Container isolation and host privilege boundaries around the engine.'],
    ]} />
  </>
)
