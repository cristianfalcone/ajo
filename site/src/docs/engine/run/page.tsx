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
      Install the runtime and the compiler together, at the same exact version. They are development dependencies:
      the compiler runs on the build host, and the runtime binary is later copied into the App’s image.
    </p>
    <Code lang="sh" code={`pnpm add -D --save-exact ajo-engine@0.1.0 ajo-engine-compiler@0.1.0`} />
    <p>
      npm rejects a host outside the packages’ declared OS and CPU. pnpm’s default configuration can install an
      incompatible package; enable <code>engine-strict</code> so it refuses as well:
    </p>
    <Code lang="text" title=".npmrc" code={`engine-strict=true`} />
    <p>
      Installation never compiles or downloads anything. Neither package has lifecycle scripts, a JavaScript
      launcher, a downloader or runtime npm dependencies. Each contains one executable, its <code>PIN</code>,
      checksums, provenance record, the ISC license and the third-party notices. Keep the lockfile from this
      installation so later builds use the same pair.
    </p>

    <H2 id="toolchain">Keep the toolchain separate</H2>
    <p>
      If the application is developed on macOS or Windows, do not make the native pair a mandatory dependency of the
      project: no support is claimed there, and npm rejects the installation. Install it instead in its own directory
      on a verified Linux host, such as a dedicated Linux environment or virtual machine, and point Kit at it. This is
      how this website is built.
    </p>
    <Code lang="sh" code={`mkdir -p /path/to/ajo-toolchain
cd /path/to/ajo-toolchain
pnpm add -D --save-exact ajo-engine@0.1.0 ajo-engine-compiler@0.1.0`} />
    <p>
      The executables are then at <code>/path/to/ajo-toolchain/node_modules/.bin/ajo-engine-compiler</code> and{' '}
      <code>/path/to/ajo-toolchain/node_modules/.bin/ajo-engine</code>. The application’s own dependencies stay
      portable.
    </p>

    <H2 id="seal">Build and seal</H2>
    <p>
      <code>kit build</code> has a single target, the engine. It writes a staging tree to <code>.ajo/</code>, described
      in <a href="/docs/kit/build#kit-build">Build and configuration</a>. Without a compiler, it stops there and prints
      the command to run next:
    </p>
    <Code lang="sh" code={`pnpm exec kit build`} />
    <Code lang="text" title="Output" code={`ajo-engine-compiler --input .ajo/compiler.json --output dist/ajo`} />
    <p>
      With <code>--compiler</code>, Kit runs that command itself. It removes any previous <code>dist/ajo</code> and
      seals the staging tree into a fresh one:
    </p>
    <Code lang="sh" code={`pnpm exec kit build --compiler /path/to/ajo-toolchain/node_modules/.bin/ajo-engine-compiler`} />
    <p>
      When the compiler is installed in the project, package scripts can name it directly, because they
      see <code>node_modules/.bin</code> on their path:
    </p>
    <Code lang="json" title="package.json" code={`{
  "scripts": {
    "build": "kit build",
    "artifact": "kit build --compiler ajo-engine-compiler"
  }
}`} />
    <p>
      The descriptor is the handoff contract between Kit and the compiler: the module graph, the client assets, the
      compiled migrations and the App’s declared authority. <a href="/docs/engine/artifact">The artifact</a> explains
      what the compiler does with it.
    </p>

    <H3 id="keep-source">Debug seals</H3>
    <p>
      <code>kit build</code> passes no options to the compiler, so run it yourself on the staged descriptor, with an
      output path that does not exist yet, for a seal that keeps its source. <a href="/docs/engine/artifact#source">Source
      stripping</a> explains what that changes and why it stays out of production.
    </p>
    <Code lang="sh" code={`/path/to/ajo-toolchain/node_modules/.bin/ajo-engine-compiler --keep-source --input .ajo/compiler.json --output .ajo/debug`} />

    <H2 id="run">Run the artifact</H2>
    <p>
      <code>ajo-engine</code> takes the artifact directory. Any further arguments are passed to the application. The
      process reads its configuration from the environment:
    </p>
    <Code lang="sh" code={`NODE_ENV=production HOST=127.0.0.1 PORT=8080 APP_URL=http://localhost:8080 \\
  /path/to/ajo-toolchain/node_modules/.bin/ajo-engine dist/ajo`} />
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
        The runtime’s ISC license and third-party notices travel with any image you redistribute. Ajo Server’s{' '}
        <a href="/docs/server/deploy#image">image guide</a> shows one way to include them.
      </li>
    </ul>

    <Cards items={[
      ['/docs/engine/artifact', 'The artifact', 'Manifest fields, feature evidence and fail-closed loading.'],
      ['/docs/kit/build', 'Build and configuration', 'The Kit side: descriptor configuration and plugins.'],
      ['/docs/server/deploy', 'Deploy an App', 'Package the artifact in an image and deploy it.'],
    ]} />

    <Source href={[
      'https://github.com/cristianfalcone/ajo-js/blob/main/packages/ajo-engine/README.md',
      'https://github.com/cristianfalcone/ajo-kit/blob/main/packages/ajo-kit/README.md',
    ]} />
  </>
)
