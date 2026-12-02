import { Art } from '../../components/art'
import { Cards, Code, H2, Note, Source, Table } from '../ui'

export default () => (
  <>
    <figure class="doc-figure">
      <Art name="kit" alt="A small wooden pier linking three cabins over calm water." />
    </figure>

    <p>
      Ajo Kit turns Ajo components into a complete web app with almost no boilerplate. You do not configure a router,
      wire up a separate API layer, or set up WebSockets for live updates. Folders under <code>src/</code> become
      routes, and your server code sits right next to the page that renders it.
    </p>
    <p>
      Want a working example first? Run the <a href="/docs/start">Quick start</a> to generate Ajo Notes in one command.
    </p>

    <H2 id="source">The four files that matter</H2>
    <p>
      Kit only gives special meaning to four file names inside <code>src/</code>. Every other file is just ordinary
      code you import wherever you like.
    </p>
    <Table
      head={['File', 'What it does']}
      rows={[
        [<code>page.tsx</code>, <>The UI component rendered for that URL. See <a href="/docs/kit/routing">Routing</a>.</>],
        [<code>layout.tsx</code>, 'Wraps every page inside its folder and subfolders (headers, sidebars, shared shells).'],
        [<code>handler.ts</code>, <>Server code for that route: <a href="/docs/kit/loaders">data loaders</a>, <a href="/docs/kit/actions">form actions</a>, and <a href="/docs/kit/api">API methods</a>.</>],
        [<code>wares.ts</code>, <>Middleware that runs for every route in that folder and below (auth, CSRF, logging).</>],
      ]}
    />
    <p>
      Pages and layouts can be <code>.ts</code>, <code>.tsx</code>, <code>.js</code>, or <code>.jsx</code>. Put{' '}
      <code>src/notes/handler.ts</code> beside <code>src/notes/page.tsx</code>, and you have a server-rendered route
      with typed data and form writes in two small files.
    </p>

    <H2 id="cli">One CLI: pnpm kit</H2>
    <p>
      <code>ajo-kit</code> installs a local <code>kit</code> executable in your project. Run commands with{' '}
      <code>pnpm kit</code> (nothing global to install) and add <code>--help</code> to any subcommand for its flags.
    </p>
    <Table
      head={['Command', 'When you use it', 'Options']}
      rows={[
        [<code>kit dev</code>, 'Start the local Vite dev server with SSR and live reload. Picks the next free port if 5173 is busy.', <><code>-p, --port</code> (default <code>5173</code>)</>],
        [<code>kit build</code>, <>Build client assets, the closed server bundle, and compiled migrations into <code>.ajo/</code>. If <code>ajo-engine-compiler</code> is installed, also seals <code>dist/ajo</code> automatically.</>, 'None'],
        [<code>kit migrate</code>, <>Create, apply, roll back, and inspect SQLite migrations in <code>db/migrations</code>.</>, <><code>-d, --database</code> (default <code>./database.sqlite</code>)</>],
        [<code>kit seed</code>, <>Run each <code>db/seeds/*.ts</code> file in alphabetical order, calling its exported <code>seed(db)</code>.</>, <code>-d, --database</code>],
      ]}
    />
    <Code lang="sh" code={`pnpm kit dev -p 3000`} />
    <p>
      Other <code>ajo-*</code> packages can plug extra commands into <code>pnpm kit</code>. For example,{' '}
      <code>ajo-kit-server</code> adds <code>kit host</code> and <code>kit deploy</code> (covered in{' '}
      <a href="/docs/start/deploy">Deploy your first App</a>).
    </p>
    <Note title="TypeScript in migrations and seeds">
      <p>
        <code>kit migrate</code> and <code>kit seed</code> run TypeScript files using Node’s built-in type stripping.
        Stick to erasable TypeScript syntax (types and interfaces are great; avoid <code>enum</code>).
      </p>
    </Note>

    <H2 id="hosts">Dev runs on Node; production runs on Ajo Engine</H2>
    <p>
      Node 22.18 or newer powers local development (Vite), Vitest tests, and the <code>kit</code> CLI. It is not used
      to serve production traffic.
    </p>
    <p>
      When you run <code>pnpm kit build</code>, Kit checks that your server code uses only Kit and{' '}
      <a href="/docs/engine">Ajo Engine</a> modules, rejecting Node built-ins up front so you never hit a runtime
      surprise after deploying.
    </p>

    <H2 id="files">Root project files</H2>
    <p>
      Outside <code>src/</code>, a Kit project only needs a handful of standard files (see the{' '}
      <a href="/docs/start#starter">starter tour</a> for a complete working example):
    </p>
    <Table
      head={['Path', 'Purpose']}
      rows={[
        [<code>package.json</code>, <>Sets <code>"type": "module"</code>, pins exact versions, and optionally adds a <a href="/docs/kit/build#engine-config"><code>kit.engine</code> block</a> declaring production permissions.</>],
        [<code>vite.config.ts</code>, <>Registers the <code>kit()</code> Vite plugin (see <a href="/docs/kit/build#vite">Build and configuration</a>).</>],
        [<code>tsconfig.json</code>, <>Configures Ajo JSX and optional <code>{'"/src/*": ["./src/*"]'}</code> path aliases.</>],
        [<code>index.html</code>, 'HTML shell with the three SSR slots described below.'],
        [<code>pnpm-workspace.yaml</code>, <>Approves native install scripts like <code>better-sqlite3</code> and <code>esbuild</code>.</>],
        [<><code>db/migrations</code>, <code>db/seeds</code></>, <>Optional SQLite schema history and seed scripts (<a href="/docs/kit/database">Database</a>).</>],
        [<code>.env</code>, 'Optional local environment variables, loaded automatically by pnpm kit.'],
        [<><code>.ajo/</code>, <code>dist/ajo</code></>, 'Generated build and sealed engine output. Keep both in .gitignore.'],
      ]}
    />

    <H2 id="document">How index.html works</H2>
    <p>On every server render, Kit fills three comment slots inside <code>index.html</code>:</p>
    <Table
      head={['Slot', 'Replaced with']}
      rows={[
        [<code>{'<!-- ssr:head -->'}</code>, <>Merged title, meta, and link tags from the route’s <a href="/docs/kit/loaders#head"><code>head()</code> loaders</a>.</>],
        [<code>{'<!-- ssr:data -->'}</code>, <>A <code>{'<script type="application/json" id="__SSR__">'}</code> payload with initial route data for the browser.</>],
        [<code>{'<!-- ssr:root -->'}</code>, <>The server-rendered HTML that the browser client picks up inside <code>id="root"</code>.</>],
      ]}
    />
    <p>
      You do not need a client entry file: <code>/src/client</code> automatically resolves to{' '}
      <code>ajo-kit/client</code>, and sets <code>data-ajo-ready="true"</code> on <code>{'<html>'}</code> once active
      so browser tests know when hydration finished. <code>kit dev</code> supplies a fallback template if{' '}
      <code>index.html</code> is missing; <code>kit build</code> requires the file.
    </p>
    <Note kind="tip" title="Avoid duplicate titles">
      <p>
        If your routes set page titles with <code>head()</code>, leave static <code>{'<title>'}</code> tags out of{' '}
        <code>index.html</code> so browsers always use the route’s title.
      </p>
    </Note>

    <H2 id="starter">The official starter</H2>
    <p>
      Need a reference app that puts all of this together? The <a href="/docs/start">Quick start</a> creates Ajo Notes:
      registration, cookie sessions with CSRF protection, SQLite migrations, owner-only notes, live tab updates, and
      outbound email.
    </p>

    <Cards items={[
      ['/docs/kit/routing', 'Routing', 'Nested layouts, dynamic segments, route groups, and client navigation.'],
      ['/docs/kit/loaders', 'Loaders', 'Load server data beside each page with page(), layout(), and head().'],
      ['/docs/kit/actions', 'Actions', 'Handle form writes with progressive enhancement and Valibot validation.'],
      ['/docs/kit/live', 'Live updates', 'Push fresh server data to open browser tabs in two lines.'],
    ]} />

    <Source href="https://github.com/cristianfalcone/ajo/blob/main/packages/ajo-kit/README.md" />
  </>
)
