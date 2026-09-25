import { Cards, Code, H2, H3, Note, Source, Table } from '../../ui'

export default () => (
  <>
    <p>
      A Kit application has one production target: Ajo Engine. <code>kit build</code> prepares everything the engine
      compiler needs, checks that the server code can run there, and records what the application is allowed to touch.
      This page covers that build, the descriptor it writes, how to declare engine authority and plugins, and the Vite
      and Node APIs underneath the <code>kit</code> command.
    </p>

    <H2 id="kit-build">kit build</H2>
    <p>
      The command runs Vite twice with your <code>vite.config.ts</code>, once for the browser and once for the server,
      and stages the results in <code>.ajo/</code>, which it clears first.
    </p>
    <Code lang="text" title=".ajo/" code={`client/               transformed client assets and index.html
server/entry.js       generated engine entry
server/chunks/        routes, handlers, middleware and their dependencies
server/migrations/    one module per migration, plugins and project
compiler.json         the descriptor for ajo-engine-compiler`} />
    <p>
      The server build bundles every dependency into one closed module graph and resolves packages through their{' '}
      <code>ajo</code> export condition, which selects the engine versions of modules such as{' '}
      <code>ajo-kit/database</code>. Kit then audits the emitted code and fails the build, listing each finding, when it
      contains:
    </p>
    <ul>
      <li>a Node builtin, such as <code>node:fs</code>;</li>
      <li>any other import that is neither relative nor a <code>runtime:*</code> engine module;</li>
      <li>a dynamic <code>import()</code> whose argument is not a string literal;</li>
      <li>a CSS or TypeScript import that survived the server build;</li>
      <li>
        <code>Intl</code> APIs other than <code>Intl.DateTimeFormat</code> and <code>Intl.RelativeTimeFormat</code>, or a
        read of <code>navigator.{'language'}</code>.
      </li>
    </ul>
    <p>
      Without options, <code>kit build</code> ends by printing the command that seals the staging tree:
    </p>
    <Code lang="sh" code={`ajo-engine-compiler --input .ajo/compiler.json --output dist/ajo`} />
    <p>
      With <code>--compiler &lt;path&gt;</code> it removes any previous <code>dist/ajo</code> and runs the given compiler
      executable with those arguments. The official starter keeps this as a script, where the installed binary name
      resolves.
    </p>
    <Code lang="json" title="package.json" code={`{
  "scripts": {
    "build": "kit build",
    "artifact": "kit build --compiler ajo-engine-compiler"
  }
}`} />
    <p>
      The compiler and engine are native Linux x64 tools. <a href="/docs/engine/run">Seal and run</a> covers
      installing them and running <code>dist/ajo</code>.
    </p>

    <H2 id="descriptor">The descriptor</H2>
    <p>
      <code>.ajo/compiler.json</code> is the handoff between Kit and the compiler. It uses schema 1 and lists the staged
      modules, the compiled migrations and client assets, and the application’s declared authority. This abridged
      example comes from the official starter, which uses
      authentication, HTTP mail and the Ajo Server plugin:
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
  "migrations": [
    { "name": "plugin/ajo-kit-auth/0001_initial", "module": "server/migrations/migration-0001-Bx9cAYx6.js" },
    { "name": "project/0001_notes", "module": "server/migrations/migration-0007-7hM6PtWW.js" }
  ],
  "env": {
    "required": ["NODE_ENV", "APP_URL", "MAIL_FROM", "MAIL_TOKEN", "MAIL_URL"],
    "optional": ["APP_SECRET", "DATABASE_PATH", "TRUST_PROXY", "AJO_TIMING", "HOST", "PORT", "AJO_ORIGINS_FILE"]
  },
  "data": { "required": true },
  "fs": { "roots": ["/ajo/data", "/ajo/origin"] },
  "ipc": { "pipes": [] },
  "capabilities": ["runtime:net"]
}`} />
    <Table
      head={['Field', 'Contents']}
      rows={[
        [<code>modules</code>, 'Every emitted server module, the entry first.'],
        [<code>client</code>, <>The client asset directory, always <code>client</code>.</>],
        [<code>migrations</code>, 'Compiled migrations with their qualified names, in name order. Duplicate names fail the build.'],
        [<code>env</code>, <>Kit’s base variables followed by the sorted names you declare. The base lists are <code>NODE_ENV</code> and <code>APP_URL</code> (required) and <code>APP_SECRET</code>, <code>DATABASE_PATH</code>, <code>TRUST_PROXY</code>, <code>AJO_TIMING</code>, <code>HOST</code> and <code>PORT</code> (optional).</>],
        [<code>data.required</code>, <>True when the server imports <code>ajo-kit/database</code>, the root middleware exports <code>bootstrap</code>, or there are migrations. The engine then refuses to start without <code>AJO_DATA</code>.</>],
        [<><code>fs.roots</code>, <code>ipc.pipes</code></>, 'The declared filesystem roots and named pipes, sorted.'],
        [<code>capabilities</code>, <><code>runtime:net</code> when the graph includes the HTTP transport of <code>ajo-kit-mail</code>; otherwise empty.</>],
      ]}
    />

    <H2 id="engine-config">Declaring engine authority</H2>
    <p>
      Beyond Kit’s base variables, everything the descriptor declares about the environment, filesystem roots and
      pipes comes from <code>package.json#kit.engine</code>, in the application and in its plugins. Every field is
      optional, and an absent block declares nothing.
    </p>
    <Code lang="json" title="package.json" code={`{
  "kit": {
    "engine": {
      "env": { "required": ["MAIL_FROM", "MAIL_URL", "MAIL_TOKEN"] },
      "fs": { "roots": ["/ajo/data"] }
    }
  }
}`} />
    <Table
      head={['Field', 'Meaning']}
      rows={[
        [<code>env.required</code>, 'Variables that must be set and non-empty, or the engine refuses to start.'],
        [<code>env.optional</code>, 'Variables the application reads when they are set.'],
        [<code>fs.roots</code>, <>Directories the engine’s filesystem and SQLite access may use. Declare <code>/ajo/data</code> for a database on disk.</>],
        [<code>ipc.pipes</code>, 'Named pipes (FIFOs) the application may write to.'],
      ]}
    />
    <p>The build validates this block and fails with the name of the offending entry when:</p>
    <ul>
      <li>
        it contains a key other than <code>env</code>, <code>fs</code> and <code>ipc</code>, or other than{' '}
        <code>required</code>/<code>optional</code>, <code>roots</code> and <code>pipes</code> inside them;
      </li>
      <li>a value is not an array of non-empty strings, or repeats an entry;</li>
      <li>
        a variable name does not match <code>{'^[A-Z_][A-Z0-9_]*$'}</code>, repeats one of Kit’s base variables, or
        appears in both lists;
      </li>
      <li>
        a path is not an absolute, normalized POSIX path: no backslashes, no <code>.</code> or <code>..</code> segments,
        no repeated or trailing slash.
      </li>
    </ul>
    <p>
      Declaring a root does not create it, and setting <code>AJO_DATA</code> grants nothing by itself: the data directory
      must exist and sit inside a declared root. <a href="/docs/kit/database#data-on-disk">Data on disk</a> walks through
      the SQLite case.
    </p>

    <H2 id="plugins">Plugins</H2>
    <p>
      Kit discovers plugins among the packages your <code>package.json</code> lists in <code>dependencies</code> or{' '}
      <code>devDependencies</code>. A plugin is an installed package whose name starts with <code>ajo-</code> (other
      than <code>ajo-kit</code>) and whose manifest has a <code>kit</code> block. The installed manifest’s name must
      match the declared one, or Kit stops with an error.
    </p>
    <Table
      head={['Field', 'Effect']}
      rows={[
        [<code>alias</code>, <>Adds an <code>@kit/&lt;alias&gt;</code> import alias for the package.</>],
        [<code>serverOnly</code>, 'Blocks the package from the client module graph.'],
        [<code>migrations</code>, <>A folder of migrations, stored as <code>plugin/&lt;package&gt;/&lt;name&gt;</code>. See <a href="/docs/kit/database#sources">sources and identities</a>.</>],
        [<code>commands</code>, <>A module exporting <code>register(cli)</code>, which adds subcommands to <code>kit</code>.</>],
        [<code>engine</code>, <>An <code>env</code>, <code>fs</code> and <code>ipc</code> block with the same shape and rules as the application’s.</>],
      ]}
    />
    <Code lang="json" title="node_modules/ajo-kit-auth/package.json (excerpt)" code={`{
  "kit": { "alias": "auth", "serverOnly": true, "migrations": "./dist/migrations/" }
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
      Each plugin’s <code>engine</code> block is validated on its own, and errors carry the plugin’s name. The build then
      combines every declaration with the application’s. Shared entries appear once, and a variable that any contributor
      requires is required in the descriptor even if another lists it as optional.
    </p>
    <p>
      That is how <code>ajo-kit-server</code> adds <code>kit deploy</code> and the managed origin file. When the combined
      declaration names both <code>AJO_ORIGINS_FILE</code> and the <code>/ajo/origin</code> root, the build loads Kit’s
      reader for that file; other applications never load it. The Ajo Server host provides <code>/ajo/origin</code> as a
      read-only mount, even for an App without custom domains. To run such an artifact directly on the engine, provide
      the same mount.
    </p>

    <H2 id="vite">Vite API</H2>
    <p><code>ajo-kit/vite</code> exports the plugin that turns a Vite project into a Kit application.</p>
    <Code lang="ts" title="vite.config.ts" code={`import { defineConfig } from 'vite'
import { kit } from 'ajo-kit/vite'
import unocss from 'unocss/vite'

export default defineConfig({
  // The client entry owns a virtual route graph; keep it in Vite's plugin pipeline.
  optimizeDeps: { exclude: ['ajo-kit/client'] },
  plugins: [...kit({ css: ['virtual:uno.css'], guard: [/\\/src\\/database/] }), unocss()],
})`} />
    <p>
      <code>kit(options?)</code> returns an array of plugins: the route and handler registries, the <code>@kit</code>{' '}
      aliases, the server-only guard, CSS entries and hot updates for pages and layouts.
    </p>
    <Table
      head={['Export', 'Purpose']}
      rows={[
        [<code>options.guard</code>, <>Extra patterns for modules that must never reach the browser. Each is a <code>RegExp</code>, a substring, or a function of the module id. They add to the defaults, which cover every <code>handler</code> and <code>wares</code> file and every <code>serverOnly</code> plugin.</>],
        [<code>options.css</code>, 'Style entries imported by the client before the application hydrates.'],
        [<code>jsx</code>, <><code>{"{ jsx: 'automatic', jsxImportSource: 'ajo' }"}</code>, for configurations that pass JSX options through Vite’s <code>esbuild</code> setting.</>],
        [<code>defaults</code>, <>The CLI’s paths: <code>./database.sqlite</code>, <code>db/migrations</code> and <code>db/seeds</code>.</>],
      ]}
    />
    <p>
      A module named <code>*.client.ts</code> (or <code>.js</code>, <code>.tsx</code>, <code>.jsx</code>) is treated as
      safe for the browser and bypasses the guard patterns; its own imports are still checked. When the guard trips,
      the error shows the chain of imports that led there.
    </p>

    <H2 id="node">Node host API</H2>
    <p>
      <code>ajo-kit/node</code> exposes what the <code>kit</code> command uses, for test harnesses and custom scripts.
      Node is only the development, build and test host; there is no Node production server.
    </p>
    <Code lang="ts" title="tests/server.ts" code={`import { dev, listen } from 'ajo-kit/node'

const app = await dev({ hmr: false })
const port = await listen(app, 4173, { strict: true })`} />
    <Table
      head={['Export', 'Behavior']}
      rows={[
        [<code>dev(options?)</code>, <>Creates the development server: Vite in middleware mode plus Kit’s server, rendering <code>./index.html</code> (or a built-in template when it is missing). Reloads server routes when a handler, middleware, page or layout file changes. <code>options.hmr</code> is passed to Vite.</>],
        [<code>listen(app, port = 5173, {'{ strict }'})</code>, <>Starts an HTTP server and resolves the port it bound. When the port is taken it tries the next one, unless <code>strict</code> is set, in which case it rejects.</>],
        [<code>build()</code>, <>Runs the engine build in the current directory and resolves <code>{'{ descriptor, findings, staging }'}</code>.</>],
        [<code>compile(html)</code>, <>Returns a function that fills the <code>{'<!-- ssr:name -->'}</code> slots of an HTML template; missing slots become empty.</>],
      ]}
    />
    <p>
      The <code>default</code> faces of <code>ajo-kit/database</code> and <code>ajo-kit/platform</code> are likewise
      Node shims for Vite, tests and CLI commands, not production runtimes.
    </p>

    <H2 id="environment">Production environment</H2>
    <p>The engine validates its environment before it runs migrations or opens a port.</p>
    <Table
      head={['Variable', 'Meaning']}
      rows={[
        [<code>NODE_ENV</code>, <>Must be <code>production</code>.</>],
        [<code>APP_URL</code>, <>Required. The public origin as an absolute http or https URL; <code>origin(req)</code> builds canonical links from it.</>],
        [<code>APP_SECRET</code>, <>Required when the server includes <code>ajo-kit-auth</code>. Use a random value of at least 32 characters.</>],
        [<><code>AJO_DATA</code>, <code>DATABASE_PATH</code></>, <>The data directory and a database file relative to it; see <a href="/docs/kit/database#data-on-disk">Data on disk</a>.</>],
        [<><code>HOST</code>, <code>PORT</code></>, <>The listen address, <code>0.0.0.0</code> and <code>8080</code> by default.</>],
        [<code>TRUST_PROXY</code>, <><code>1</code> or <code>true</code> to trust <code>X-Forwarded-For</code> and <code>X-Forwarded-Proto</code> from your proxy.</>],
        [<code>AJO_TIMING</code>, <>Any value other than empty, <code>0</code>, <code>false</code> or <code>off</code> adds <code>Server-Timing</code> and <code>X-Ajo-Bytes</code> headers and route timing logs.</>],
        [<code>AJO_ORIGINS_FILE</code>, <>Set by the host for managed origins; it must be <code>/ajo/origin/origins.json</code>.</>],
      ]}
    />
    <p>
      The engine checks the <code>Host</code> of every request before it serves assets or routes. Without managed
      origins the host must be <code>APP_URL</code>’s; anything else receives <code>421 Misdirected Request</code>.
      Point <code>APP_URL</code> at the exact address clients use, including when you run the artifact locally.
    </p>
    <H3 id="managed-origins">Managed origins</H3>
    <p>
      An Ajo Server host can serve one App on several domains. It writes an <code>ajo.origins/v1</code> manifest of one
      to nine unique HTTPS origins to <code>/ajo/origin/origins.json</code> and sets <code>AJO_ORIGINS_FILE</code>. Then{' '}
      <code>APP_URL</code> must be an exact HTTPS origin, without path, port or credentials, and must appear in that list.
      Requests for any listed host are admitted, and responses carry <code>X-Ajo-Origins: v1</code>.
    </p>
    <Note kind="note" title="Aliases stay separate">
      <p>
        <code>origin(req)</code> keeps producing canonical links from <code>APP_URL</code>, while{' '}
        <code>requestOrigin(req)</code> returns the alias the visitor used. Aliases do not redirect, and cookies, sessions
        and passkey registrations are not shared between them.
      </p>
    </Note>

    <Cards items={[
      ['/docs/engine/run', 'Seal and run', 'Install the native pair, seal the build and run it.'],
      ['/docs/engine/artifact', 'The artifact', 'What the sealed directory contains and how it loads.'],
      ['/docs/kit/database', 'Database', 'Migrations and the data directory.'],
      ['/docs/server/deploy', 'Deploy an App', 'Ship the artifact to an Ajo Server host.'],
    ]} />
    <Source href="https://github.com/cristianfalcone/ajo-kit/blob/main/packages/ajo-kit/README.md" label="ajo-kit README" />
  </>
)
