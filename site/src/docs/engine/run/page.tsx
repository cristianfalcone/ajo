import { Cards, Code, H2, H3, Source } from '../../ui'

export default () => (
  <>
    <p>
      This page takes a Kit application, here a small notes App, from <code>kit build</code> to a running engine
      process. Sealing and running happen on a <a href="/docs/engine#platforms">verified Linux x64 host</a>. UI
      development can happen elsewhere; only these steps need the native tools.
    </p>

    <H2 id="install">Install the native pair</H2>
    <p>
      Install the runtime and the compiler together, at the same exact version, as optional dependencies of the App:
      the compiler runs on the build host, and the runtime binary later goes into the App’s image.
    </p>
    <Code lang="sh" code={`pnpm add --save-optional --save-exact ajo-engine@0.2.0 ajo-engine-compiler@0.2.0`} />
    <p>
      Installation never compiles or downloads anything. Neither package has lifecycle scripts, a JavaScript
      launcher, a downloader or runtime npm dependencies. Each contains one executable, its <code>PIN</code>,
      checksums, provenance record, the ISC license and the third-party notices. Keep the lockfile from this
      installation so later builds use the same pair.
    </p>

    <H2 id="toolchain">Where the toolchain runs</H2>
    <p>
      Both packages declare Linux and x64. pnpm skips an optional dependency whose declared OS or CPU does not match
      the machine, so on macOS or Windows the same project installs without the pair and UI development works as
      usual; no support is claimed there. Seal and run on a verified Linux host, such as a dedicated Linux environment
      or virtual machine, from the same lockfile.
    </p>

    <H2 id="seal">Build and seal</H2>
    <p>
      <code>kit build</code> has a single target, the engine. It writes a staging tree to <code>.ajo/</code>, described
      in <a href="/docs/kit/build#kit-build">Build and configuration</a>. When the project has{' '}
      <code>ajo-engine-compiler</code> installed, Kit then removes any previous <code>dist/ajo</code> and runs the
      compiler on the staged descriptor, which seals a fresh one:
    </p>
    <Code lang="sh" code={`pnpm kit build`} />
    <Code lang="text" title="Output" code={`✓ Staged .ajo
✓ Sealed dist/ajo`} />
    <p>
      Without the compiler, where pnpm skipped the pair or before it is installed, the build stops after staging and
      still succeeds; it says it did not seal:
    </p>
    <Code lang="text" title="Output" code={`✓ Staged .ajo
○ Not sealed: ajo-engine-compiler is not installed
next: On Linux x64, pnpm add --save-optional --save-exact ajo-engine ajo-engine-compiler, then pnpm kit build`} />
    <p>
      The descriptor is the handoff contract between Kit and the compiler: the module graph, the client assets and
      the App’s declared authority. <a href="/docs/engine/artifact">The artifact</a> explains what the compiler does
      with it.
    </p>

    <H3 id="keep-source">Debug seals</H3>
    <p>
      <code>kit build</code> passes no options to the compiler, so run it yourself on the staged descriptor, with an
      output path that does not exist yet, for a seal that keeps its source. <a href="/docs/engine/artifact#source">Source
      stripping</a> explains what that changes and why it stays out of production.
    </p>
    <Code lang="sh" code={`pnpm exec ajo-engine-compiler --keep-source --input .ajo/compiler.json --output .ajo/debug`} />

    <H2 id="run">Run the artifact</H2>
    <p>
      <code>ajo-engine</code> takes the artifact directory. Any further arguments are passed to the application. The
      process reads its configuration from the environment:
    </p>
    <Code lang="sh" code={`NODE_ENV=production HOST=127.0.0.1 PORT=8080 APP_URL=http://localhost:8080 \\
  pnpm exec ajo-engine dist/ajo`} />
    <p>
      Kit declares <code>NODE_ENV</code> and <code>APP_URL</code> as required in every descriptor, and an App adds its
      own names under <code>kit.engine.env</code>. A required name that is missing at startup stops the engine before
      any application code runs; <a href="/docs/kit/build#environment">Production environment</a> lists every variable.
      Refusals are printed on standard error and name what is missing:
    </p>
    <Code lang="text" code={`[ajo] [error] artifact requires environment variable 'MAIL_URL'`} />

    <H2 id="data">The data root</H2>
    <p>
      An App that stores SQLite on disk also needs a writable data root in <code>AJO_DATA</code>, inside a declared
      filesystem root; <a href="/docs/kit/database#data-on-disk">Data on disk</a> walks through it. An App
      with <code>ajo-kit-server</code> installed also declares <code>/ajo/origin</code>, so a direct run needs that
      directory as well; see <a href="/docs/server/host#origins">Origins and CSRF</a>.
    </p>

    <H2 id="checklist">Before you package it</H2>
    <ul>
      <li>The runtime and compiler come from the same release; the artifact’s pin matches the runtime’s.</li>
      <li>The artifact was sealed without <code>--keep-source</code>.</li>
      <li>Every required variable, the data root and each declared root exist where the App will run.</li>
      <li>
        The runtime’s ISC license and third-party notices travel with any image you redistribute.{' '}
        <code>kit deploy</code> includes them in <a href="/docs/server/deploy#image">the App image</a> it writes.
      </li>
    </ul>

    <Cards items={[
      ['/docs/engine/artifact', 'The artifact', 'Manifest fields, the feature scan and fail-closed loading.'],
      ['/docs/kit/build', 'Build and configuration', 'The Kit side: descriptor configuration and plugins.'],
      ['/docs/start/deploy', 'Deploy your first App', 'Seal, package and deploy an App in one step.'],
    ]} />

    <Source href={[
      'https://www.npmjs.com/package/ajo-engine',
      'https://github.com/cristianfalcone/ajo-kit/blob/main/packages/ajo-kit/README.md',
    ]} />
  </>
)
