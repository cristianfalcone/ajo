import { Cards, Code, H2, H3, Note, Source, Table } from '../../ui'

export default () => (
  <>
    <p>
      <code>ajo-engine-compiler</code> turns an application into a sealed artifact directory, and{' '}
      <code>ajo-engine</code> loads nothing else. The directory is a contract between the two: it names the exact
      engine it was written for, every module and asset with its hash, the authority the App declared and what the
      compiler found in its code. This page describes that contract and what the runtime checks before any
      application code runs.
    </p>

    <H2 id="modes">Two ways in</H2>
    <p>The compiler has two modes:</p>
    <Code lang="text" code={`ajo-engine-compiler [--keep-source] <entry.js> <outdir>
ajo-engine-compiler [--keep-source] --input <descriptor.json> --output <outdir>`} />
    <Table
      head={['Mode', 'Input', 'Module grants']}
      rows={[
        [
          'Direct',
          'One ESM entry and its static import graph.',
          'Every known runtime module. A development and test convenience.',
        ],
        [
          'Descriptor',
          <>The staging tree from <code>kit build</code>: <code>.ajo/compiler.json</code>, schema 1.</>,
          <>The explicit capability declarations, plus the <code>runtime:*</code> imports the compiler discovers.</>,
        ],
      ]}
    />
    <p>
      The descriptor is the build handoff: a closed module graph with the client assets, the compiled migrations and
      the App’s declared authority. Kit writes it on every build, and <code>kit build --compiler</code> runs the
      compiler on it. In both modes, filesystem roots and FIFO declarations are separate authority checks. A broad
      module grant does not bypass them.
    </p>
    <p>A Kit App declares that authority in <code>package.json</code>:</p>
    <Code lang="json" title="package.json" code={`{
  "kit": {
    "engine": {
      "env": { "required": ["MAIL_URL"], "optional": [] },
      "fs": { "roots": ["/ajo/data"] },
      "ipc": { "pipes": [] }
    }
  }
}`} />
    <p>
      Installed <code>ajo-*</code> plugins may add their own <code>kit.engine</code> blocks, which Kit merges into the
      descriptor. <a href="/docs/kit/build">Build and configuration</a> covers that side.
    </p>

    <H2 id="contents">What the directory contains</H2>
    <Code lang="text" code={`dist/ajo/
  manifest.json    the contract described below
  chunk-<n>.bin    one precompiled bytecode chunk per module
  client/          hashed static assets, when the descriptor names them
  scan.json        the per-module feature-evidence sidecar`} />
    <p>
      Treat the directory as one unit. Copy all of it, including the manifest, into the image; a missing or altered
      file stops the runtime.
    </p>

    <H2 id="manifest">manifest.json</H2>
    <p>The current manifest is schema 3.</p>
    <Table
      head={['Field', 'Meaning']}
      rows={[
        [<code>schema</code>, <><code>3</code>.</>],
        [<code>engine</code>, 'The exact engine pin the bytecode was written for.'],
        [<code>entry</code>, 'The module evaluated first.'],
        [<code>chunks[]</code>, <><code>{'{ name, file, sha256 }'}</code> for every module, with the hash of its chunk file.</>],
        [<code>capabilities[]</code>, <>Declared module grants plus discovered <code>runtime:*</code> imports; every known module in direct mode.</>],
        [<code>client</code>, <><code>null</code>, or <code>{'{ root, assets: [{ file, size, sha256 }] }'}</code>.</>],
        [<code>env</code>, <><code>{'{ required: [], optional: [] }'}</code>, the App’s declared environment.</>],
        [<code>data</code>, <><code>{'{ required: bool }'}</code>, whether the App needs a writable data root.</>],
        [<code>fs</code>, <><code>{'{ roots: [] }'}</code>, the only paths <code>runtime:fs</code> will ever resolve.</>],
        [<code>ipc</code>, <><code>{'{ pipes: [] }'}</code>, the only FIFOs <code>writePipe</code> will open.</>],
        [<code>migrations[]</code>, <><code>{'{ name, module }'}</code>, the compiled migration registry, in order.</>],
        [<code>evidence</code>, 'The aggregate feature scan, described below.'],
      ]}
    />

    <H3 id="pin">Engine pin and resealing</H3>
    <p>
      Bytecode belongs to one QuickJS-NG build. The manifest’s <code>engine</code> value must equal the runtime’s
      pin, for example <code>quickjs-ng-0.16.1-bc27</code>, or the runtime refuses to start. When you move to a
      runtime with a different pin, seal the App again with the matching compiler. A new upstream tag, a
      bytecode-affecting configuration change, or a module or export added to, removed from or renamed in the runtime
      surface requires a pin update; fixes within an existing surface do not automatically change it. A pin change
      requires resealing every artifact, and the pin does not uniquely identify a compiled binary.
    </p>

    <H3 id="source">Source stripping</H3>
    <p>
      Source text is stripped by default. Production chunks keep function names and line and column tables, so stack
      traces stay named and located, but they carry no source. <code>--keep-source</code> produces a source-bearing
      debug seal. The format does not forbid such a seal, so keep that option out of production packaging.
    </p>

    <H2 id="evidence">Feature evidence</H2>
    <p>
      The compiler scans every module’s opcodes, globals and imports and sorts each guardable feature family into
      one of three states: <code>required</code>, <code>absent</code> or <code>uncertain</code>. Dynamic access such
      as <code>globalThis[name]</code> makes a family uncertain: the scan prefers honesty to optimism. The manifest
      carries the aggregate; <code>scan.json</code> carries the per-module detail and is pinned by its hash
      in <code>evidence.sidecar</code>.
    </p>
    <p>These are the families the current compiler records, and whether the current runtime profile supports them:</p>
    <Table
      head={['Family', 'Recorded when the code uses', 'Supported']}
      rows={[
        [<code>array-from-async</code>, <code>Array.fromAsync</code>, 'Yes'],
        [<code>atomics-shared-array-buffer</code>, <><code>Atomics</code> or <code>SharedArrayBuffer</code></>, 'Yes'],
        [<code>disposable-stack</code>, <><code>DisposableStack</code>, <code>AsyncDisposableStack</code> or <code>using</code></>, 'Yes'],
        [<code>disposal-symbols</code>, <><code>Symbol.dispose</code>, <code>Symbol.asyncDispose</code> or <code>using</code></>, 'Yes'],
        [<code>iterator-helpers</code>, <>The <code>Iterator</code> or <code>AsyncIterator</code> global</>, 'Yes'],
        [<code>dynamic-code</code>, <><code>eval</code> or the <code>Function</code> constructor</>, 'No, never'],
        [<code>weakref-finalization-registry</code>, <><code>WeakRef</code> or <code>FinalizationRegistry</code></>, 'No'],
      ]}
    />
    <p>
      The compiler records requirements even when the production profile cannot meet them, so it can successfully
      seal an artifact that will not run. The runtime rejects an artifact that requires an unsupported family before
      it opens any bytecode chunk. <code>dynamic-code</code> is never admitted into the parserless runtime.
    </p>
    <Note kind="caution" title="Uncertain is not absent">
      <p>
        An uncertain family is recorded, not rejected at load. It means the scan could not prove the code avoids that
        family. Treat it as a question to answer in your own code, not as evidence that the feature is unused.
      </p>
    </Note>

    <H2 id="loading">Fail-closed loading</H2>
    <p><code>ajo-engine &lt;artifact&gt;</code> refuses to start when it finds any of these:</p>
    <ul>
      <li>a missing file, or a file whose hash does not match the manifest;</li>
      <li>a schema other than 3, or an engine pin other than its own;</li>
      <li>a capability the runtime cannot provide;</li>
      <li>a required feature family outside the runtime profile;</li>
      <li>an invalid or unavailable declared filesystem root;</li>
      <li>a missing required environment variable;</li>
      <li>
        no usable data root in <code>AJO_DATA</code> when <code>data.required</code> is set.
      </li>
    </ul>
    <p>
      Bytecode chunks are hashed again at the read used for execution, not only at startup. Each refusal is printed on
      standard error with the reason:
    </p>
    <Code lang="text" code={`[ajo] [error] artifact engine mismatch: expected quickjs-ng-0.16.1-bc27
[ajo] [error] artifact requires a valid data root through AJO_DATA`} />

    <H3 id="ipc">IPC timing</H3>
    <p>
      FIFO declarations are checked for shape and path at startup. Whether the FIFO exists, is a FIFO and has a
      reader is checked when <code>writePipe</code> is called. A pipe that is temporarily absent does not by itself
      prevent the artifact from starting; the write fails and the caller can retry.
    </p>

    <H2 id="limits">What loading does not prove</H2>
    <p>
      Validation precedes evaluation of the entry module, but initialization can still fail after the application
      has begun to cause effects, such as applying migrations. Startup is not a transaction over arbitrary effects.
    </p>
    <p>
      Hashes prove that the files are consistent with the manifest. They do not prove who published the artifact,
      and they do not make untrusted bytecode safe to run. The engine’s trust model assumes bytecode from a build and
      deployment pipeline you control; the <a href="/docs/engine/security">security model</a> explains why.
    </p>

    <Cards items={[
      ['/docs/engine/run', 'Seal and run', 'Produce an artifact with kit build and start it.'],
      ['/docs/engine/runtime', 'Runtime surface', 'What each declared capability gives the App.'],
      ['/docs/engine/security', 'Security model', 'Trust, enforced interfaces and documented residuals.'],
    ]} />

    <Source href="https://github.com/cristianfalcone/ajo-js/blob/main/docs/artifact.md" />
  </>
)
