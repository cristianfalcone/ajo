import { Cards, Code, H2, Source, Table } from '../../../docs/ui'

export default () => (
  <>
    <p>
      When you are ready to ship, <code>pnpm kit build</code> turns your development Vite project into a verified,
      self-contained artifact for <a href="/technology/engine">Ajo Engine</a>. Along the way it checks that no Node-only
      imports slipped into server code and writes an exact manifest of every permission your app needs.
    </p>

    <H2 id="kit-build">What pnpm kit build produces</H2>
    <p>
      Kit runs Vite twice (browser bundle + closed server bundle) and stages the output into <code>.ajo/</code>:
    </p>
    <Code lang="text" title=".ajo/" code={`client/               browser JS/CSS assets and index.html
server/entry.js       generated engine entry point
server/chunks/        routes, handlers, middleware, and bundled dependencies
server/migrations/    compiled project and plugin migrations
compiler.json         handoff manifest for ajo-engine-compiler`} />
    <p>
      The server build resolves packages through their <code>ajo</code> export condition (picking engine-native modules
      such as <code>ajo-kit/database</code>) and audits the output before finishing. The build fails immediately with
      exact locations if it finds:
    </p>
    <ul>
      <li>Any Node built-in (like <code>node:fs</code> or <code>node:crypto</code>).</li>
      <li>Any bare external import other than relative paths or <code>runtime:*</code> engine modules.</li>
      <li>A dynamic <code>import()</code> whose path is not a static string literal.</li>
      <li>A leftover CSS or TypeScript import inside the server bundle.</li>
    </ul>
    <p>
      If <code>ajo-engine-compiler</code> is installed in your project, <code>pnpm kit build</code> automatically seals{' '}
      <code>.ajo/</code> into <code>dist/ajo</code> right afterward (otherwise it stops at staging and lets you know).
      See <a href="/technology/engine/run#seal">Seal and run</a>.
    </p>

    <H2 id="engine-config">Declaring permissions in package.json</H2>
    <p>
      Ajo Engine denies unlisted environment variables, folders, and outbound network access by default. Declare what
      your app needs under <code>package.json#kit.engine</code> (every field is optional):
    </p>
    <Code lang="json" title="package.json" code={`{
  "kit": {
    "engine": {
      "env": { "required": ["MAIL_FROM", "MAIL_URL", "MAIL_TOKEN"] },
      "fs": { "roots": ["/ajo/data"] },
      "net": true
    }
  }
}`} />
    <Table
      head={['Field', 'What it grants or requires']}
      rows={[
        [<code>env.required</code>, 'Environment variables that must be non-empty at startup, or the engine refuses to boot.'],
        [<code>env.optional</code>, <>Optional variables your app may read (Kit’s built-ins are <code>DATABASE_PATH</code>, <code>TRUST_PROXY</code>, <code>AJO_TIMING</code>, <code>HOST</code>, and <code>PORT</code>).</>],
        [<code>fs.roots</code>, <>Absolute POSIX directories SQLite and filesystem calls may access (e.g. <code>/ajo/data</code>). Declaring a root does not create the directory.</>],
        [<code>ipc.pipes</code>, 'Exact named pipes (FIFOs) the app is allowed to write to.'],
        [<code>net</code>, <>Set <code>true</code> to allow outbound server <code>fetch</code> via <code>runtime:net</code> (declared automatically by <code>ajo-kit-mail</code>).</>],
      ]}
    />
    <p>
      The build validates <code>kit.engine</code> strictly: unknown keys, duplicate entries, invalid env var names
      (must match <code>{'^[A-Z_][A-Z0-9_]*$'}</code> and not repeat Kit’s base vars), or non-normalized paths
      (backslashes, <code>.</code>, <code>..</code>, trailing/double slashes) all fail the build clearly. See{' '}
      <a href="/technology/kit/database#data-on-disk">Data on disk</a> for wiring SQLite inside a declared root.
    </p>

    <H2 id="descriptor">Inside .ajo/compiler.json</H2>
    <p>
      <code>.ajo/compiler.json</code> (schema 1) combines your app’s <code>kit.engine</code> block with every installed
      plugin’s declarations and hands the closed module graph to <code>ajo-engine-compiler</code>:
    </p>
    <Code lang="json" title=".ajo/compiler.json (abridged)" code={`{
  "schema": 1,
  "entry": "server/entry.js",
  "modules": [
    "server/entry.js",
    "server/chunks/handler-C0AW08qE.js",
    "server/migrations/migration-0001-Bx9cAYx6.js",
    "server/migrations/migration-0007-7hM6PtWW.js"
  ],
  "client": "client",
  "env": {
    "required": ["NODE_ENV", "APP_URL", "APP_SECRET", "MAIL_FROM", "MAIL_TOKEN", "MAIL_URL"]
  },
  "data": { "required": true },
  "fs": { "roots": ["/ajo/data", "/ajo/origin"] },
  "ipc": { "pipes": [] },
  "capabilities": ["runtime:net"]
}`} />
    <Table
      head={['Field', 'Contents']}
      rows={[
        [<code>modules</code>, 'Every emitted server module, starting with entry.'],
        [<code>client</code>, <>Client asset folder (always <code>client</code>).</>],
        [<code>env.required</code>, <>Kit’s base vars (<code>NODE_ENV</code>, <code>APP_URL</code>) plus sorted app and plugin requirements.</>],
        [<code>data.required</code>, <>True whenever the app uses <code>ajo-kit/database</code>, exports <code>bootstrap</code>, or ships migrations; requires <code>AJO_DATA</code> at startup.</>],
        [<><code>fs.roots</code>, <code>ipc.pipes</code></>, 'Sorted merged filesystem roots and named pipes.'],
        [<code>capabilities</code>, <>Includes <code>runtime:net</code> if the app or any plugin declares <code>net: true</code>.</>],
      ]}
    />

    <H2 id="plugins">How Kit plugins work</H2>
    <p>
      Any installed dependency whose package name starts with <code>ajo-</code> (other than <code>ajo-kit</code>) and
      whose <code>package.json</code> contains a <code>kit</code> block is automatically discovered as a plugin:
    </p>
    <Table
      head={['Field', 'Effect']}
      rows={[
        [<code>serverOnly</code>, 'Prevents browser code from importing the package.'],
        [<code>migrations</code>, <>Folder of plugin migrations stored as <code>plugin/&lt;package&gt;/&lt;name&gt;</code> (<a href="/technology/kit/database#sources">sources and identities</a>).</>],
        [<code>commands</code>, <>Module exporting <code>register(cli)</code> to add <code>pnpm kit</code> subcommands.</>],
        [<code>engine</code>, 'Declares env, fs, ipc, and net permissions merged automatically into compiler.json.'],
      ]}
    />
    <Code lang="json" title="node_modules/ajo-kit-auth/package.json (excerpt)" code={`{
  "kit": {
    "serverOnly": true,
    "migrations": "./dist/migrations/",
    "engine": { "env": { "required": ["APP_SECRET"] } }
  }
}`} />
    <Code lang="json" title="node_modules/ajo-kit-server/package.json (excerpt)" code={`{
  "kit": {
    "serverOnly": true,
    "commands": "dist/commands.js",
    "engine": {
      "env": { "optional": ["AJO_ORIGINS_FILE"] },
      "fs": { "roots": ["/ajo/origin"] }
    }
  }
}`} />
    <p>
      Declarations merge cleanly: if any plugin requires an env var or sets <code>net: true</code>, it applies to the
      final artifact. When both <code>AJO_ORIGINS_FILE</code> and <code>/ajo/origin</code> are declared (as{' '}
      <code>ajo-kit-server</code> does), Kit enables its managed origins reader (<a href="/technology/server/host#origins">Origins and CSRF</a>).
    </p>

    <H2 id="environment">Production environment variables</H2>
    <p>Ajo Engine validates these variables before running migrations or listening for traffic:</p>
    <Table
      head={['Variable', 'Purpose']}
      rows={[
        [<code>NODE_ENV</code>, <>Required. Must be <code>production</code>; Kit refuses any other value on the engine.</>],
        [<code>APP_URL</code>, <>Required. Absolute http/https public origin used by <code>origin(req)</code> and Host header checks.</>],
        [<code>APP_SECRET</code>, <>Required when using <code>ajo-kit-auth</code>. Must be a real random secret of 32+ characters.</>],
        [<><code>AJO_DATA</code>, <code>DATABASE_PATH</code></>, <>Data directory and relative SQLite path (<a href="/technology/kit/database#data-on-disk">Data on disk</a>).</>],
        [<><code>HOST</code>, <code>PORT</code></>, <>Listen address (default <code>0.0.0.0</code>) and port 1 to 65535 (default <code>8080</code>).</>],
        [<code>TRUST_PROXY</code>, <>Set <code>1</code> or <code>true</code> behind a trusted reverse proxy to honor the last <code>X-Forwarded-For</code> and <code>X-Forwarded-Proto</code> entries.</>],
        [<code>AJO_TIMING</code>, <>Any truthy value (other than empty, <code>0</code>, <code>false</code>, <code>off</code>) enables <code>Server-Timing</code> headers and timing logs.</>],
        [<code>AJO_ORIGINS_FILE</code>, <>Set by Ajo Server for <a href="/technology/server/host#origins">managed origins</a> (reads <code>/ajo/origin/origins.json</code> per request, failing closed if invalid).</>],
      ]}
    />
    <p>
      Every incoming request’s <code>Host</code> header is checked automatically: without managed origins, anything
      other than <code>APP_URL</code>’s host returns <code>421 Misdirected Request</code>.
    </p>

    <H2 id="vite">Vite plugin options</H2>
    <p><code>ajo-kit/vite</code> wires up routes, SSR, HMR, and server-only guards in <code>vite.config.ts</code>:</p>
    <Code lang="ts" title="vite.config.ts" code={`import { defineConfig } from 'vite'
import { kit } from 'ajo-kit/vite'
import unocss from 'unocss/vite'

export default defineConfig({
  plugins: [...kit({ css: ['virtual:uno.css'], guard: [/\\/src\\/database/] }), unocss()],
})`} />
    <Table
      head={['Option', 'Purpose']}
      rows={[
        [<code>css</code>, 'Stylesheet entries loaded before hydration so the first paint is styled in dev and production.'],
        [<code>guard</code>, <>Extra <code>RegExp</code>, substring, or predicate rules blocking server-only files from the browser bundle (files named <code>*.client.*</code> bypass the guard, though their imports are still checked).</>],
      ]}
    />

    <H2 id="node">Programmatic Node API (for tests)</H2>
    <p>
      <code>ajo-kit/node</code> exposes the dev/build helpers behind <code>pnpm kit</code> so test suites can boot your
      app programmatically (Node is never a production server):
    </p>
    <Code lang="ts" title="tests/server.ts" code={`import { dev, listen } from 'ajo-kit/node'

const app = await dev({ hmr: false })
const port = await listen(app, 4173, { strict: true })`} />
    <Table
      head={['Export', 'What it does']}
      rows={[
        [<code>dev(options?)</code>, 'Returns a Node HTTP listener combining Vite middleware and Kit SSR with route reloading.'],
        [<code>listen(listener, port = 5173, {'{ strict }'})</code>, 'Starts HTTP on port (auto-increments if taken unless strict: true) and resolves the bound port.'],
        [<code>build()</code>, 'Runs the full .ajo/ engine build in the current working directory.'],
      ]}
    />

    <Cards items={[
      ['/technology/engine/run', 'Seal and run', 'Install the engine binaries, seal dist/ajo, and run it.'],
      ['/technology/engine/artifact', 'The artifact', 'Inspect the sealed directory and fail-closed startup.'],
      ['/technology/kit/database', 'Database', 'Migrations and persistent SQLite data roots.'],
      ['/technology/server/deploy', 'Deploy an App', 'Ship your sealed app to an Ajo Server host.'],
    ]} />
    <Source href="https://github.com/cristianfalcone/ajo/blob/main/packages/ajo-kit/README.md" />
  </>
)
