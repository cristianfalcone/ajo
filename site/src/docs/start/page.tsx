import { Art } from '../../components/art'
import { Cards, Code, H2, Table } from '../ui'

export default () => (
  <>
    <figure class="doc-figure">
      <Art name="mascot-lantern" alt="Ajo holding a small glowing lantern, lighting the way." />
    </figure>

    <p>
      <code>pnpm create ajo</code> creates a working App from the official starter, Ajo Notes: a small private notebook
      with accounts, SQLite and live updates, built with Ajo, Kit, <a href="/docs/packages/auth">ajo-kit-auth</a>,
      {' '}<a href="/docs/packages/mail">ajo-kit-mail</a> and <a href="/docs/packages/playa">Playa</a>. You need
      {' '}<strong>Node 22.18 or newer</strong> and pnpm. Node is only the development host; production runs on
      {' '}<a href="/docs/engine">Ajo Engine</a>.
    </p>

    <H2 id="create">Create the App</H2>
    <Code lang="sh" code={`pnpm create ajo notes`} />
    <p>
      The directory must be new or empty. The command copies the starter into it and names the project after the
      directory, runs <code>git init</code> when Git is installed and the directory is not already inside a repository,
      and installs the dependencies. Then it runs the starter’s setup, which writes a private <code>.env</code> (mode
      0600) with a generated <code>APP_SECRET</code> and applies the migrations to <code>./database.sqlite</code>. Every Ajo
      package is pinned to the release that <code>create-ajo</code> was published with.
    </p>

    <H2 id="run">Run it</H2>
    <Code lang="sh" code={`cd notes
pnpm kit dev`} />
    <p>
      Kit starts a Vite development server on <a href="http://localhost:5173">http://localhost:5173</a>. Create an account
      and add a note, then open <code>/notes</code> in a second tab to watch changes arrive. In development, a mailbox on
      the notes page captures messages instead of contacting an email provider. Edit a page or layout and it updates in
      place.
    </p>

    <H2 id="starter">What the starter contains</H2>
    <Table
      head={['Path', 'What it does']}
      rows={[
        [<code>package.json</code>, <>The scripts, exact dependency versions and the <a href="/docs/kit/build#engine-config"><code>kit.engine</code> block</a>: the data directory and the optional mail variables.</>],
        [<code>pnpm-workspace.yaml</code>, <>Allows the install scripts of <code>argon2</code> and <code>esbuild</code>, and no others.</>],
        [<><code>vite.config.ts</code>, <code>uno.config.ts</code></>, <>Registers the <code>kit()</code> plugin, keeps the database and mail modules out of the browser, and styles the pages with Playa.</>],
        [<code>tsconfig.json</code>, 'Compiles JSX to Ajo and type-checks the project strictly.'],
        [<code>index.html</code>, <>The document, with the three <code>ssr:</code> slots Kit fills on every server render.</>],
        [<><code>src/layout.tsx</code>, <code>src/page.tsx</code></>, <>The header every page shares and the public welcome page at <code>/</code>.</>],
        [<code>src/wares.ts</code>, 'Loads the mail setup and runs the session and CSRF middleware.'],
        [<code>src/(account)</code>, 'Registration and sign-in forms and actions behind a guest guard.'],
        [<code>src/notes</code>, 'A protected loader, owner-scoped actions, live data and the development mailbox.'],
        [<code>src/verify/[signature]</code>, 'Checks the signed, expiring link that verifies an email address.'],
        [<code>src/database.ts</code>, 'A typed schema combining the auth tables with the notes.'],
        [<code>src/mail.ts</code>, 'Captures mail in development. In production it uses an HTTP provider, or leaves mail off until its variables are set.'],
        [<code>db/migrations/0001_notes.ts</code>, 'The notes table, its owner foreign key and an index, with up and down.'],
        [<code>scripts/setup.mjs</code>, <>The setup that <code>pnpm create ajo</code> ran. Run again, it keeps an existing <code>.env</code>.</>],
        [<code>tests</code>, 'HTTP tests for accounts, notes and mail, migration tests and a browser journey.'],
      ]}
    />
    <p>
      The project’s <code>README.md</code> explains each of these, the environment variables, the tests, the production
      build and the first deploy. <a href="/docs/kit/routing">Routing</a>, <a href="/docs/kit/loaders">Loaders</a>,
      {' '}<a href="/docs/kit/actions">Actions</a> and <a href="/docs/kit/live">Live updates</a> describe the conventions
      the files follow.
    </p>

    <H2 id="next">Where to go next</H2>
    <Cards items={[
      ['/docs/ajo/components', 'Components', 'Arguments, the render loop, and when to use each kind.'],
      ['/docs/kit/routing', 'Routing', 'Dynamic segments, nested layouts and pending navigation.'],
      ['/docs/kit/database', 'Database', 'SQLite, migrations and seeds.'],
      ['/docs/packages/auth', 'Authentication', 'Sessions, CSRF, guards, tokens and passkeys.'],
    ]} />
  </>
)
