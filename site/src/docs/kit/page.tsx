import { Art } from '../../components/art'
import { Cards, Code, H2, Note, Source, Table } from '../ui'

export default () => (
  <>
    <figure class="doc-figure">
      <Art name="kit" alt="A small wooden pier linking three lit cabins over calm water." />
    </figure>

    <p>
      Ajo Kit turns Ajo components into an application. Files under <code>src</code> become routes, server loaders
      and actions sit next to the pages that use them, and one command line runs development, builds, migrations and
      seeds. This page lists the files a Kit application needs and every <code>kit</code> command. To build a first
      route step by step, follow the <a href="/docs/start">quick start</a>.
    </p>

    <H2 id="hosts">Where it runs</H2>
    <p>
      Node 22.18 or newer is the host for development, builds, tests and the <code>kit</code> command. It is not a
      production server. A built application runs only on <a href="/docs/engine">Ajo Engine</a>, which loads its own
      platform and database modules. The Node versions that Kit ships exist so that Vite, Vitest and the CLI can run
      your code on your machine.
    </p>

    <H2 id="files">Project files</H2>
    <p>A Kit application is an ES module package with a small set of files at its root.</p>
    <Table
      head={['Path', 'Purpose']}
      rows={[
        [<code>package.json</code>, <>Declares <code>"type": "module"</code>, the <code>kit</code> scripts and the dependencies. An optional <code>kit.engine</code> block declares what the engine may access.</>],
        [<code>pnpm-workspace.yaml</code>, <>Allows the install scripts of dependencies such as <code>better-sqlite3</code> and <code>esbuild</code>.</>],
        [<code>vite.config.ts</code>, <>Registers the <code>kit()</code> Vite plugin.</>],
        [<code>tsconfig.json</code>, 'Compiles JSX to Ajo and type-checks the project.'],
        [<code>index.html</code>, 'The document template, with three slots Kit fills on every server render.'],
        [<code>src/</code>, 'Routes, handlers, middleware and the rest of your application code.'],
        [<><code>db/migrations</code>, <code>db/seeds</code></>, <>Optional. Migrations and seed files for the <a href="/docs/kit/database">database</a>.</>],
        [<code>.env</code>, <>Optional local environment values. The <code>kit</code> command loads this file before it runs.</>],
        [<><code>.ajo/</code>, <code>dist/ajo</code></>, <>Build output: the staged engine inputs and the sealed artifact. Keep both out of version control.</>],
      ]}
    />

    <H2 id="package">package.json</H2>
    <p>
      The package must be an ES module. Pin exact versions; <code>ajo-kit</code> 0.3.2 declares <code>ajo</code>
      ^0.1.35 and <code>vite</code> ^8.0.16 as peer dependencies.
    </p>
    <Code lang="json" title="package.json" code={`{
  "name": "notes",
  "private": true,
  "type": "module",
  "scripts": {
    "dev": "kit dev",
    "build": "kit build",
    "artifact": "kit build --compiler ajo-engine-compiler"
  },
  "dependencies": {
    "ajo": "0.1.35",
    "ajo-kit": "0.3.2"
  },
  "devDependencies": {
    "@types/node": "25.9.3",
    "typescript": "6.0.3",
    "vite": "8.0.16"
  },
  "engines": {
    "node": ">=22.18.0"
  }
}`} />
    <p>
      The <code>artifact</code> script needs the <code>ajo-engine-compiler</code> package, which is installed separately
      on a supported Linux host; <a href="/docs/engine/run">Seal and run</a> covers it. An application that keeps SQLite
      files on disk also declares its data directory under <code>kit.engine</code>, as described
      in <a href="/docs/kit/build">Build and configuration</a>.
    </p>

    <H2 id="vite">vite.config.ts</H2>
    <Code lang="ts" title="vite.config.ts" code={`import { defineConfig } from 'vite'
import { kit } from 'ajo-kit/vite'

export default defineConfig({
  // The client entry imports a virtual route graph; keep it in Vite's plugin pipeline.
  optimizeDeps: { exclude: ['ajo-kit/client'] },
  plugins: [...kit()],
})`} />
    <p>
      <code>kit()</code> returns a list of plugins. Together they generate the route and handler registries from
      {' '}<code>src</code>, resolve the <code>@kit</code> aliases, keep <code>handler</code> and <code>wares</code> modules
      (and server-only plugin packages) out of the browser bundle, and give pages and layouts hot updates. Its
      {' '}<code>css</code> and <code>guard</code> options are described in <a href="/docs/kit/build">Build and configuration</a>.
    </p>

    <H2 id="typescript">tsconfig.json</H2>
    <p>
      JSX compiles through Ajo’s automatic runtime. If you import modules with absolute <code>/src/…</code> paths, also
      add <code>{'"paths": { "/src/*": ["./src/*"] }'}</code> so TypeScript resolves them the way Vite does.
    </p>
    <Code lang="json" title="tsconfig.json" code={`{
  "compilerOptions": {
    "target": "ESNext",
    "lib": ["ESNext", "DOM"],
    "types": ["node", "vite/client"],
    "module": "ESNext",
    "moduleResolution": "bundler",
    "allowImportingTsExtensions": true,
    "isolatedModules": true,
    "noEmit": true,
    "strict": true,
    "jsx": "react-jsx",
    "jsxImportSource": "ajo"
  },
  "exclude": ["node_modules", "dist", ".ajo"]
}`} />

    <H2 id="document">index.html</H2>
    <Code lang="html" title="index.html" code={`<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="UTF-8">
  <meta name="viewport" content="width=device-width, initial-scale=1.0">
  <!-- ssr:head -->
</head>
<body>
  <!-- ssr:data -->
  <div id="root"><!-- ssr:root --></div>
  <script src="/src/client" type="module"></script>
</body>
</html>`} />
    <Table
      head={['Slot', 'Filled with']}
      rows={[
        [<code>{'<!-- ssr:head -->'}</code>, <>The title, meta and link tags merged from the route’s <a href="/docs/kit/loaders#head"><code>head()</code> loaders</a>.</>],
        [<code>{'<!-- ssr:data -->'}</code>, <>A <code>{'<script type="application/json" id="__SSR__">'}</code> with the route state the client starts from.</>],
        [<code>{'<!-- ssr:root -->'}</code>, <>The rendered route. The client takes over the element with <code>id="root"</code>.</>],
      ]}
    />
    <p>
      <code>/src/client</code> is an alias for <code>ajo-kit/client</code>, so the application has no client entry file
      of its own. Once the client has started it sets <code>data-ajo-ready="true"</code> on the <code>html</code> element,
      which browser tests can wait for. <code>kit dev</code> falls back to this same document when
      {' '}<code>index.html</code> is missing; <code>kit build</code> needs the file.
    </p>
    <Note kind="tip">
      <p>
        If your <code>head()</code> loaders set a title, leave <code>{'<title>'}</code> out of <code>index.html</code>.
        A document uses its first <code>{'<title>'}</code> element, and the static one would come first.
      </p>
    </Note>

    <H2 id="source">The src directory</H2>
    <p>
      Four file names have a meaning to Kit. Everything else under <code>src</code> is ordinary application code, imported
      where you need it.
    </p>
    <Table
      head={['File', 'Role']}
      rows={[
        [<code>page.tsx</code>, <>The component for a URL. See <a href="/docs/kit/routing">Routing</a>.</>],
        [<code>layout.tsx</code>, 'A component that wraps every page below its directory.'],
        [<code>handler.ts</code>, <>Server code for that directory: <a href="/docs/kit/loaders">loaders</a>, <a href="/docs/kit/actions">actions</a> and <a href="/docs/kit/api">API methods</a>.</>],
        [<code>wares.ts</code>, <>Middleware for that directory and everything below it. See <a href="/docs/kit/api">API routes and middleware</a>.</>],
      ]}
    />
    <p>
      Pages and layouts may be <code>.js</code>, <code>.jsx</code>, <code>.ts</code> or <code>.tsx</code> files.
    </p>

    <H2 id="starter">The standalone starter</H2>
    <p>
      The <code>ajo-kit</code> repository includes a complete starter in <code>packages/template</code>: Ajo Notes, a
      small private notebook built with Ajo, Kit, <a href="/docs/packages/auth">ajo-kit-auth</a>,
      {' '}<a href="/docs/packages/mail">ajo-kit-mail</a> and <a href="/docs/packages/playa">Playa</a>. It demonstrates
      account registration, cookie sessions with CSRF protection, SQLite migrations, notes visible only to their owner,
      live updates across tabs, and an action that emails you your latest 50 notes. In development, a mailbox on the
      page captures messages instead of contacting an email provider.
    </p>
    <p>
      The starter is not published as a package. Copy the contents of that directory into a new project outside the
      Ajo workspace and rename <code>name</code> in its <code>package.json</code>. With Node 22.18 or newer and pnpm
      11.15.0:
    </p>
    <Code lang="sh" code={`pnpm install
pnpm run setup
pnpm dev`} />
    <p>
      <code>pnpm run setup</code> creates a private <code>.env</code> (mode 0600) with a generated <code>APP_SECRET</code>,
      or keeps the one that exists, then runs the auth plugin’s and the project’s migrations. Open
      {' '}<a href="http://localhost:5173">http://localhost:5173</a>, create an account and add a note. Open
      {' '}<code>/notes</code> in a second tab to watch changes arrive.
    </p>
    <Table
      head={['Path', 'What to read there']}
      rows={[
        [<code>src/wares.ts</code>, 'Configures auth and mail; runs the session and CSRF middleware.'],
        [<code>src/(account)</code>, 'Registration and sign-in forms and actions behind a guest guard.'],
        [<code>src/database.ts</code>, 'A typed schema combining the auth tables with the app’s notes.'],
        [<code>db/migrations/0001_notes.ts</code>, 'The notes table, its owner foreign key and an index, with up and down.'],
        [<code>src/notes</code>, 'A protected loader, owner-scoped actions, live data and the development mailbox.'],
        [<code>src/mail.ts</code>, 'Captures mail in development; uses an explicit HTTP provider in production.'],
      ]}
    />
    <p>
      Its README also covers testing, sealing the application for the engine and deploying it to Ajo Server.
    </p>

    <H2 id="cli">The kit command</H2>
    <p>
      <code>ajo-kit</code> installs a <code>kit</code> executable. Run it through package scripts, or with
      {' '}<code>pnpm exec kit</code>. <code>kit &lt;command&gt; --help</code> prints a command’s options.
    </p>
    <Table
      head={['Command', 'What it does', 'Options']}
      rows={[
        [<code>kit dev</code>, 'Starts the development server: Vite in middleware mode with server rendering. If the port is taken, it tries the next one.', <><code>-p, --port</code>, default <code>5173</code></>],
        [<code>kit build</code>, <>Builds the client, the closed server graph and the compiled migrations into <code>.ajo/</code>, and writes the <code>.ajo/compiler.json</code> descriptor. Without <code>--compiler</code> it prints the sealing command.</>, <><code>--compiler &lt;path&gt;</code> runs that <code>ajo-engine-compiler</code> executable and writes the sealed artifact to <code>dist/ajo</code>, replacing any previous one.</>],
        [<code>kit migrate up</code>, 'Runs every pending migration, from installed plugins and from the project.', <><code>-d, --database</code>, default <code>./database.sqlite</code></>],
        [<code>kit migrate down</code>, 'Rolls back the latest executed migration.', <code>-d, --database</code>],
        [<code>kit migrate status</code>, 'Lists migrations and marks the executed ones.', <code>-d, --database</code>],
        [<code>kit migrate create &lt;name&gt;</code>, <>Creates the next numbered file in <code>db/migrations</code>, such as <code>0002_tags.ts</code>, with empty <code>up()</code> and <code>down()</code>.</>, '—'],
        [<code>kit seed</code>, <>Imports each <code>db/seeds/*.ts</code> file in name order and calls its exported <code>seed(db)</code>.</>, <code>-d, --database</code>],
      ]}
    />
    <Code lang="sh" code={`pnpm exec kit dev -p 3000
pnpm exec kit migrate create tags
pnpm exec kit migrate up
pnpm exec kit migrate status --database ./scratch.sqlite`} />
    <p>
      The migrations folder is always <code>db/migrations</code> and the seeds folder is always <code>db/seeds</code>,
      relative to the directory where you run the command. Every build rejects Node built-ins and any other import
      outside the engine’s closed module graph, so those problems appear at build time.
    </p>
    <p>
      Installed <code>ajo-*</code> packages can extend the command line. <code>ajo-kit-server</code>, for example, adds
      {' '}<code>kit deploy</code>, described in <a href="/docs/server/deploy">Deploy an App</a>.
    </p>
    <Note>
      <p>
        The CLI runs TypeScript migrations and seeds with Node’s built-in type stripping, so they must use erasable
        TypeScript syntax only: type annotations and imports are fine, enums are not.
      </p>
    </Note>

    <Cards items={[
      ['/docs/start', 'Quick start', 'Create a project and render a page from server data.'],
      ['/docs/kit/routing', 'Routing', 'How files become pages, layouts and URLs.'],
      ['/docs/kit/database', 'Database', 'SQLite, migrations and seeds in detail.'],
      ['/docs/kit/build', 'Build and configuration', 'What kit build stages, and the engine descriptor.'],
    ]} />

    <Source href="https://github.com/cristianfalcone/ajo-kit/blob/main/packages/ajo-kit/README.md" label="ajo-kit README" />
  </>
)
