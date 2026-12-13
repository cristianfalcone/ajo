import { Cards, Code, H2, H3, Note, Table } from '../../../docs/ui'

export default () => (
  <>
    <p>
      A sealed artifact (<code>dist/ajo/</code>) is the only thing <code>ajo-engine</code> will ever execute. Think of
      it as a tamper-checked capsule: it holds precompiled QuickJS-NG bytecode, hashed client assets, and a{' '}
      <code>manifest.json</code> listing every permission and language feature the app needs. If a single byte or
      requirement is off, startup fails closed before any app code runs.
    </p>

    <H2 id="contents">What lives inside dist/ajo/</H2>
    <Code lang="text" code={`dist/ajo/
  manifest.json    hashes, engine pin, permissions, and feature scan
  chunk-<n>.bin    one precompiled bytecode chunk per module
  client/          hashed static browser assets (if any)`} />
    <p>
      Always copy the entire directory as one unit. Removing or editing any listed file stops the engine at boot.
    </p>

    <H2 id="input">How it gets built</H2>
    <p>
      <code>pnpm kit build</code> writes <code>.ajo/compiler.json</code> (schema 1) from your app and plugins’{' '}
      <code>package.json#kit.engine</code> blocks (<a href="/technology/kit/build">Build and configuration</a>), then hands
      it to <code>ajo-engine-compiler</code>:
    </p>
    <Code lang="text" code={`ajo-engine-compiler [--keep-source] [--scan <file>] --input <descriptor.json> --output <outdir>`} />
    <Code lang="json" title="package.json" code={`{
  "kit": {
    "engine": {
      "env": { "required": ["MAIL_URL"] },
      "fs": { "roots": ["/ajo/data"] },
      "ipc": { "pipes": [] }
    }
  }
}`} />
    <p>
      The final capabilities list merges your declared grants with every <code>runtime:*</code> import discovered in
      the module graph. Filesystem roots and IPC pipes stay separate checks, so importing a module never bypasses path
      confinement.
    </p>

    <H2 id="manifest">Inside manifest.json (schema 4)</H2>
    <Table
      head={['Field', 'What it records']}
      rows={[
        [<code>schema</code>, <>Manifest version (currently <code>4</code>).</>],
        [<code>engine</code>, 'Exact engine pin the bytecode matches.'],
        [<code>entry</code>, 'First module evaluated on startup.'],
        [<code>chunks[]</code>, <>Every module’s <code>{'{ name, file, sha256 }'}</code>.</>],
        [<code>capabilities[]</code>, <>Declared grants plus discovered <code>runtime:*</code> imports.</>],
        [<code>client</code>, <><code>null</code>, or every file under <code>client/</code> with its SHA-256.</>],
        [<code>env</code>, <><code>{'{ required: [] }'}</code>: variables that must be non-empty at startup.</>],
        [<code>data</code>, <><code>{'{ required: bool }'}</code>: whether a writable <code>AJO_DATA</code> directory is required.</>],
        [<code>fs</code>, <><code>{'{ roots: [] }'}</code>: the only directories <code>runtime:fs</code> and SQLite can touch.</>],
        [<code>ipc</code>, <><code>{'{ pipes: [] }'}</code>: exact FIFOs <code>writePipe</code> may open.</>],
        [<code>features</code>, <><code>{'{ required, absent, uncertain }'}</code> from the static feature scan.</>],
      ]}
    />

    <H3 id="pin">Engine pins and resealing</H3>
    <p>
      QuickJS-NG bytecode is tied to a specific engine build, identified by a pin such as{' '}
      <code>quickjs-ng-0.16.1-bc27-2</code>. Whenever you upgrade to an engine release with a new pin (new QuickJS-NG
      version, bytecode config change, or runtime surface change), simply reseal your app with the matching compiler.
    </p>

    <H3 id="source">Source stripping</H3>
    <p>
      Source text is stripped by default. Bytecode chunks keep function names and line/column tables so stack traces
      remain readable, without shipping your raw source code. Keep <code>--keep-source</code> strictly for local
      debugging.
    </p>

    <H2 id="features">Static feature scan</H2>
    <p>
      At seal time, the compiler inspects every module and marks each guardable JS feature family as{' '}
      <code>required</code>, <code>absent</code>, or <code>uncertain</code> (for example, dynamic lookups like{' '}
      <code>globalThis[name]</code>). Pass <code>--scan &lt;file&gt;</code> for a per-module report outside{' '}
      <code>dist/ajo</code>.
    </p>
    <Table
      head={['Feature family', 'Triggered by', 'Supported in runtime?']}
      rows={[
        [<code>array-from-async</code>, <code>Array.fromAsync</code>, 'Yes'],
        [<code>atomics-shared-array-buffer</code>, <><code>Atomics</code> or <code>SharedArrayBuffer</code></>, 'Yes'],
        [<code>disposable-stack</code>, <><code>DisposableStack</code>, <code>AsyncDisposableStack</code>, or <code>using</code></>, 'Yes'],
        [<code>disposal-symbols</code>, <><code>Symbol.dispose</code>, <code>Symbol.asyncDispose</code>, or <code>using</code></>, 'Yes'],
        [<code>iterator-helpers</code>, <><code>Iterator</code> or <code>AsyncIterator</code></>, 'Yes'],
        [<code>dynamic-code</code>, <><code>eval</code> or <code>Function</code> constructor</>, 'Never'],
        [<code>weakref-finalization-registry</code>, <><code>WeakRef</code> or <code>FinalizationRegistry</code></>, 'No'],
      ]}
    />
    <p>
      If an artifact requires an unsupported family (especially <code>dynamic-code</code>), the runtime rejects it
      before loading any chunk.
    </p>
    <Note kind="caution" title="Uncertain means “verify yourself”">
      <p>
        An <code>uncertain</code> family is warned on stderr and recorded in the manifest, not rejected at startup. It
        simply means static analysis could not prove your code avoids that feature.
      </p>
    </Note>

    <H2 id="loading">Fail-closed startup checks</H2>
    <p>
      <code>ajo-engine</code> verifies every chunk hash both at startup and right before execution, refusing to start
      with a clear stderr error if:
    </p>
    <ul>
      <li>Any listed file is missing or its SHA-256 hash does not match.</li>
      <li>The manifest schema is not 4, or the engine pin does not match.</li>
      <li>A declared capability or required feature family is unsupported.</li>
      <li>A required env var, declared filesystem root, or required <code>AJO_DATA</code> directory is missing or invalid.</li>
    </ul>
    <Code lang="text" code={`[ajo] [error] artifact engine mismatch: expected quickjs-ng-0.16.1-bc27-2
[ajo] [error] artifact requires a data root through AJO_DATA`} />

    <H3 id="ipc">Why IPC pipes check lazily</H3>
    <p>
      FIFO paths are validated at startup, while existence and active readers are checked when <code>writePipe</code>{' '}
      is called, so a briefly absent supervisor pipe does not crash boot and callers can retry cleanly.
    </p>

    <H2 id="limits">What hashes do and do not guarantee</H2>
    <p>
      Startup validation happens before app code runs, though once your entry starts (for instance applying migrations),
      later failures are not rolled back automatically. Likewise, manifest hashes guarantee internal consistency, not
      publisher authenticity or safety of untrusted bytecode. Only run artifacts sealed in your own build pipeline (see{' '}
      <a href="/technology/engine/security">Security model</a>).
    </p>

    <Cards items={[
      ['/technology/engine/run', 'Seal and run', 'Build, seal, and run your app locally in three commands.'],
      ['/technology/engine/runtime', 'Runtime surface', 'Every runtime:* module, web global, and operational bound.'],
      ['/technology/engine/security', 'Security model', 'What the engine enforces and its documented limits.'],
    ]} />
  </>
)
