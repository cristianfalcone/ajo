import { Cards, H2, Note, Source, Steps, Table } from '../../docs/ui'
import Integrity from './integrity'

export default () => (
  <>
    <H2 id="verify">What if one bit changes?</H2>
    <p>
      Engine stops if a file’s SHA-256 hash differs from the manifest. Try this check on the three bytes of{' '}
      <code>Ajo</code>. Pick a letter to flip one bit. Each lit square marks a bit that changed in the hash.
    </p>
    <Integrity />
    <p>
      A match tells you the bytes agree with the manifest. You still need to know{' '}
      <a href="/technology/engine/artifact#limits">who supplied the manifest</a>.
    </p>

    <H2 id="flow">How your app goes from source to production</H2>
    <Steps>
      <li>
        <p>
          <strong>Build in Node:</strong> <code>pnpm kit build</code> bundles your server code, client assets, and
          declared permissions into <code>.ajo/</code>.
        </p>
      </li>
      <li>
        <p>
          <strong>Seal into bytecode:</strong> <code>ajo-engine-compiler</code> validates the module graph, compiles
          every module with QuickJS-NG, and writes a <a href="/technology/engine/artifact">sealed artifact</a> with SHA-256
          hashes.
        </p>
      </li>
      <li>
        <p>
          <strong>Verify on startup:</strong> <code>ajo-engine</code> checks every file hash, version pin, and required
          environment variable before running a single line of app code.
        </p>
      </li>
      <li>
        <p>
          <strong>Serve fast on one thread:</strong> an epoll event loop handles HTTP, SSE live updates, timers, and
          worker I/O while keeping JavaScript single-threaded and predictable.
        </p>
      </li>
    </Steps>
    <p>
      On a verified Linux x64 machine, the whole workflow is two commands: <code>pnpm kit build</code> and{' '}
      <code>pnpm exec ajo-engine dist/ajo</code>. Walk through it in <a href="/technology/engine/run">Seal and run</a>.
    </p>

    <H2 id="capabilities">Built-in native capabilities</H2>
    <p>
      In the <a href="https://github.com/cristianfalcone/ajo/blob/main/ARCHITECTURE.md#measured-footprint">admin app measurements</a>,
      memory use settled at 6 to 10 MiB on Engine. The same app used 85.9 MiB on Node 22.
    </p>
    <p>
      Every capability the runtime offers lives behind an explicit <code>runtime:*</code> module that your app’s
      manifest must declare before importing. Most Kit apps use these through Kit and its auth/mail packages without
      importing them directly.
    </p>
    <Table
      head={['Area', 'What Ajo Engine provides']}
      rows={[
        ['HTTP', 'HTTP/1.1 server with bounded request bodies, connection budgets, SSE streams, and static file serving.'],
        ['Outbound fetch', 'Bounded HTTP(S) client with TLS verification for global public destinations.'],
        ['SQLite', 'Database connections, prepared statements, and consistent online backups.'],
        ['Cryptography', 'SHA-256, HMAC, Argon2id password hashing, Ed25519 keys/signatures, ES256/RS256 verification, and age encryption.'],
        ['Filesystem', 'File operations strictly confined to directories declared in the manifest.'],
        ['IPC', 'Atomic writes to exact declared FIFOs, with no arbitrary process spawning.'],
      ]}
    />
    <p>
      See <a href="/technology/engine/runtime">Runtime surface</a> for every export, web global, and limit.
    </p>

    <H2 id="packages">Two small binaries, one matched version</H2>
    <p>Ajo Engine ships on npm as two standalone static Linux executables (musl PIE) with zero runtime dependencies:</p>
    <Table
      head={['Package', 'Where it runs', 'Role']}
      rows={[
        [<code>ajo-engine</code>, 'Production host or container', 'Parserless QuickJS-NG runtime that verifies and executes sealed bytecode.'],
        [<code>ajo-engine-compiler</code>, 'Build machine or CI', 'Compiles a Kit build into the sealed dist/ajo bytecode artifact.'],
      ]}
    />
    <p>
      Always pin the exact same version of both packages: the runtime refuses to load bytecode built for a different{' '}
      <a href="/technology/engine/artifact#pin">engine pin</a> (named in each package’s <code>PIN</code> file). Each package
      also includes <code>SHA256SUMS</code>, <code>PROVENANCE.json</code>, and third-party license notices (these local
      files identify contents and build inputs, not publisher authenticity).
    </p>
    <Note title="Package names">
      <p>
        The bare package name <code>ajo</code> is the browser UI library. The native runtime packages are{' '}
        <code>ajo-engine</code> and <code>ajo-engine-compiler</code>.
      </p>
    </Note>

    <H2 id="not">What it intentionally leaves out</H2>
    <p>Ajo Engine stays tiny and auditable by saying no to general-purpose baggage:</p>
    <ul>
      <li>
        <strong>Not a drop-in Node replacement.</strong> General Node API compatibility is not a goal. Node stays your
        dev, build, and test tool; Kit rejects Node built-ins at build time.
      </li>
      <li>
        <strong>No parser or dynamic eval in production.</strong> Calling <code>eval</code> or{' '}
        <code>new Function</code> throws. Only sealed bytecode can run.
      </li>
      <li>
        <strong>No JIT compiler.</strong> QuickJS-NG shines on I/O-bound web apps (the vast majority of CRUD apps),
        not heavy number crunching.
      </li>
      <li>
        <strong>No native add-ons or Node module loader.</strong> Code comes strictly from your sealed artifact and
        declared <code>runtime:*</code> modules, with a focused subset of web globals (<code>fetch</code>,{' '}
        <code>URL</code>, <code>Intl</code>).
      </li>
    </ul>

    <H2 id="platforms">Verified platforms</H2>
    <p>
      Both native packages target Linux x64 and run without a host libc dependency. When installed as optional
      dependencies (see <a href="/technology/engine/run">Seal and run</a>), pnpm skips them cleanly on other operating
      systems.
    </p>
    <Table
      head={['Environment', 'C library', 'Status']}
      rows={[
        ['Linux x64, Alpine 3.24.1', 'musl 1.2.6', 'Verified'],
        ['Linux x64, Freedesktop 25.08 runtime', 'glibc 2.42', 'Verified'],
        ['macOS', 'n/a', 'Not supported'],
        ['Windows', 'n/a', 'Not supported'],
        ['ARM (any OS)', 'n/a', 'Not supported'],
      ]}
    />

    <H2 id="status">Pre-release status</H2>
    <p>
      Ajo Engine is pre-release: updates to the artifact format or runtime modules still move in lockstep between
      compiler and runtime pins. The full source lives in the{' '}
      <a href="https://github.com/cristianfalcone/ajo/tree/main/engine">monorepo</a>.
    </p>

    <Cards items={[
      ['/technology/engine/run', 'Seal and run', 'Install the binaries, seal a Kit app, and start it locally.'],
      ['/technology/engine/artifact', 'The artifact', 'Inspect dist/ajo, hash verification, and fail-closed startup.'],
      ['/technology/engine/runtime', 'Runtime surface', 'All runtime:* modules, web globals, and exact limits.'],
      ['/technology/engine/security', 'Security model', 'What the engine guarantees and what it leaves to the host.'],
    ]} />

    <Source href="https://www.npmjs.com/package/ajo-engine" />
  </>
)
