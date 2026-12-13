import { Cards, Code, H2, H3, Source } from '../../../docs/ui'

export default () => (
  <>
    <p>
      Want to compile and run your Kit app on Ajo Engine directly (without deploying to Ajo Server yet)? On a{' '}
      <a href="/technology/engine#platforms">verified Linux x64 machine</a>, it takes three commands: install the native pair,
      run <code>pnpm kit build</code>, and start <code>ajo-engine</code>.
    </p>

    <H2 id="install">1. Install the native pair</H2>
    <p>
      Install both packages at the exact same version as optional dependencies (the compiler seals your build; the
      runtime executes it):
    </p>
    <Code lang="sh" code={`pnpm add --save-optional --save-exact ajo-engine@0.2.0 ajo-engine-compiler@0.2.0`} />
    <p>
      Nothing compiles or downloads during install: each package simply ships a static Linux x64 executable, its{' '}
      <code>PIN</code>, checksums, provenance record, and license notices. Because they are optional dependencies,
      teammates on macOS or Windows can still install and develop UI normally while Linux x64 machines or CI seal and
      run production artifacts from the same lockfile.
    </p>

    <H2 id="seal">2. Build and seal</H2>
    <Code lang="sh" code={`pnpm kit build`} />
    <p>
      <code>pnpm kit build</code> stages your app into <code>.ajo/</code> (<a href="/technology/kit/build#kit-build">Build
      and configuration</a>) and, whenever <code>ajo-engine-compiler</code> is installed, automatically seals a fresh{' '}
      <code>dist/ajo</code> bytecode artifact:
    </p>
    <Code lang="text" title="With compiler installed" code={`✓ Staged .ajo
✓ Sealed dist/ajo`} />
    <p>On systems without the compiler, the build still succeeds after staging and prints how to seal on Linux x64:</p>
    <Code lang="text" title="Without compiler" code={`✓ Staged .ajo
○ Not sealed: ajo-engine-compiler is not installed
next: On Linux x64, pnpm add --save-optional --save-exact ajo-engine ajo-engine-compiler, then pnpm kit build`} />

    <H3 id="keep-source">Optional: debug seals with source</H3>
    <p>
      Production seals strip JavaScript source by default (<a href="/technology/engine/artifact#source">Source stripping</a>).
      If you ever need a local debug seal that retains source text, call the compiler directly against an unused output
      path:
    </p>
    <Code lang="sh" code={`pnpm exec ajo-engine-compiler --keep-source --input .ajo/compiler.json --output .ajo/debug`} />

    <H2 id="run">3. Run the sealed app</H2>
    <p>Point <code>ajo-engine</code> at <code>dist/ajo</code> and supply the required production environment variables:</p>
    <Code lang="sh" code={`NODE_ENV=production HOST=127.0.0.1 PORT=8080 APP_URL=http://localhost:8080 \\
  pnpm exec ajo-engine dist/ajo`} />
    <p>
      Every Kit app requires <code>NODE_ENV</code> and <code>APP_URL</code>, plus any extra variables declared under{' '}
      <code>kit.engine.env</code> (<a href="/technology/kit/build#environment">Production environment</a>). Missing one stops
      startup immediately with a clear message on stderr:
    </p>
    <Code lang="text" code={`[ajo] [error] artifact requires environment variable 'MAIL_URL'`} />

    <H2 id="data">Data and origin directories</H2>
    <p>
      If your app uses SQLite on disk, pass a writable <code>AJO_DATA</code> directory inside a declared filesystem
      root (<a href="/technology/kit/database#data-on-disk">Data on disk</a>). If your project also installs{' '}
      <code>ajo-kit-server</code>, its plugin declares <code>/ajo/origin</code>, so running the artifact directly
      expects that directory too (<a href="/technology/server/host#origins">Origins and CSRF</a>).
    </p>

    <H2 id="checklist">Quick pre-packaging checklist</H2>
    <ul>
      <li><code>ajo-engine</code> and <code>ajo-engine-compiler</code> match the exact same release version and pin.</li>
      <li><code>dist/ajo</code> was sealed without <code>--keep-source</code>.</li>
      <li>Every required env var, <code>AJO_DATA</code>, and declared root exists in the target container.</li>
      <li>Any redistributed image includes the engine’s ISC license and third-party notices (<code>pnpm kit deploy</code> packages these automatically in <a href="/technology/server/deploy#image">the App image</a>).</li>
    </ul>

    <Cards items={[
      ['/technology/engine/artifact', 'The artifact', 'Inspect dist/ajo, manifest fields, and fail-closed checks.'],
      ['/technology/kit/build', 'Build and configuration', 'How kit.engine declares permissions and plugins.'],
      ['/technology/server/start', 'Deploy your first App', 'Let pnpm kit deploy seal, package, and ship in one step.'],
    ]} />

    <Source href={[
      'https://www.npmjs.com/package/ajo-engine',
      'https://github.com/cristianfalcone/ajo/blob/main/packages/ajo-kit/README.md',
    ]} />
  </>
)
