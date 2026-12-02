import { Art } from '../../components/art'
import { Cards, Code, H2, Note, Steps, Table } from '../ui'

export default () => (
  <>
    <figure class="doc-figure">
      <Art name="mascot-lantern" alt="Ajo holding a small glowing lantern, lighting the way." />
    </figure>

    <p>
      The fastest way to feel how Ajo works is to run <strong>Ajo Notes</strong>, the official starter. In under a
      minute you will have a real full-stack app running locally with user accounts, a SQLite database, a local email
      inbox, and live updates across browser tabs.
    </p>
    <p>
      All you need is <strong>Node 22.18 or newer</strong> and <strong>pnpm</strong>. Node runs development, builds,
      and tests on your machine; production apps run on <a href="/docs/engine">Ajo Engine</a>.
    </p>

    <H2 id="create">1. Create the app</H2>
    <p>Run this command in any parent folder. Pass a new or empty folder name:</p>
    <Code lang="sh" code={`pnpm create ajo notes`} />
    <p>
      Behind the scenes, this copies the starter, initializes Git, installs exact pinned versions of every Ajo package,
      generates a private <code>.env</code> with a fresh <code>APP_SECRET</code>, and runs your initial migrations into{' '}
      <code>./database.sqlite</code>. Zero manual config required.
    </p>

    <H2 id="run">2. Start the dev server</H2>
    <Code lang="sh" code={`cd notes
pnpm kit dev`} />
    <p>
      Open <a href="http://localhost:5173">http://localhost:5173</a> in your browser. Once it loads, try three quick
      things to see the stack in action:
    </p>
    <Steps>
      <li>
        <p>
          <strong>Create an account and add a note.</strong> Your data saves straight to the local SQLite database.
        </p>
      </li>
      <li>
        <p>
          <strong>Watch live updates.</strong> Open <code>/notes</code> in a second browser tab, add a note in the
          first tab, and watch the second tab update automatically without refreshing.
        </p>
      </li>
      <li>
        <p>
          <strong>Inspect local email.</strong> Trigger the email action on the notes page. In development, a built-in
          capture mailbox shows outgoing emails right in the app instead of needing an email provider.
        </p>
      </li>
    </Steps>
    <Note kind="tip" title="Try editing a file">
      <p>
        Open <code>src/page.tsx</code> or <code>src/notes/page.tsx</code>, change a heading, and save. Vite updates
        the page in place while keeping your session intact.
      </p>
    </Note>

    <H2 id="starter">What is inside the starter</H2>
    <p>
      You do not need to memorize this layout right now. Keep this map handy when you start editing: the starter pairs
      Kit with <a href="/docs/packages/auth">ajo-kit-auth</a>, <a href="/docs/packages/mail">ajo-kit-mail</a>, and{' '}
      <a href="/docs/packages/playa">Playa</a>.
    </p>
    <Table
      head={['Path', 'Role']}
      rows={[
        [<><code>src/layout.tsx</code>, <code>src/page.tsx</code></>, <>Shared page shell and the public welcome page at <code>/</code>.</>],
        [<code>src/notes</code>, 'Your first full feature: protected data loader, form actions, live updates, and dev mailbox.'],
        [<code>src/(account)</code>, 'Sign-up and sign-in pages wrapped in a guest-only guard.'],
        [<code>src/verify/[signature]</code>, 'Verifies signed, expiring email confirmation links.'],
        [<code>src/wares.ts</code>, 'App-wide middleware for cookie sessions, CSRF protection, and mail setup.'],
        [<><code>src/database.ts</code>, <code>db/migrations/</code></>, 'Typed SQLite schema (auth tables + notes) and reversible migrations.'],
        [<code>src/mail.ts</code>, 'Captures emails locally in dev; switches to HTTP mail in production once secrets are set.'],
        [<code>package.json</code>, <>Scripts, pinned versions, and the <a href="/docs/kit/build#engine-config"><code>kit.engine</code> block</a> for production permissions.</>],
        [<><code>vite.config.ts</code>, <code>uno.config.ts</code>, <code>tsconfig.json</code>, <code>index.html</code></>, 'Wiring for the Kit Vite plugin, Playa styles, Ajo JSX, and server-render slots.'],
        [<><code>pnpm-workspace.yaml</code>, <code>scripts/setup.mjs</code>, <code>tests/</code></>, 'Allowed native build scripts, repeatable local setup, and HTTP + browser tests.'],
      ]}
    />
    <p>
      The starter’s own <code>README.md</code> walks through its environment variables and test suite. To see the
      rules these files follow, read <a href="/docs/kit/routing">Routing</a>, <a href="/docs/kit/loaders">Loaders</a>,{' '}
      <a href="/docs/kit/actions">Actions</a>, and <a href="/docs/kit/live">Live updates</a>.
    </p>

    <H2 id="next">Where to go next</H2>
    <Cards items={[
      ['/docs/start/deploy', 'Deploy your first App', 'Put this starter live over HTTPS on your machine or DigitalOcean.'],
      ['/docs/ajo/components', 'Components', 'Learn how stateless functions and stateful generators work.'],
      ['/docs/kit/routing', 'Routing', 'See how folders turn into pages, layouts, and dynamic URLs.'],
      ['/docs/packages/auth', 'Authentication', 'Explore sessions, CSRF, route guards, tokens, and passkeys.'],
    ]} />
  </>
)
