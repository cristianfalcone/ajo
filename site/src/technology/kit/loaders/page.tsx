import { Cards, Code, H2, Note, Source, Table } from '../../../docs/ui'

export default () => (
  <>
    <p>
      Every route folder can have a <code>handler.ts</code> right next to its <code>page.tsx</code> or{' '}
      <code>layout.tsx</code>. That file runs strictly on the server (never bundled for the browser), so you can query
      SQLite, check permissions, and read secrets directly, then hand clean JSON straight to your component’s{' '}
      <code>data</code> arg.
    </p>

    <H2 id="exports">The three loader exports</H2>
    <Table
      head={['Export', 'When it runs', 'Returns']}
      rows={[
        [<code>layout(req, parent)</code>, <>Every page in or below this folder (when a <code>layout.tsx</code> exists here).</>, <>The layout’s <code>data</code>.</>],
        [<code>page(req, parent)</code>, 'When this folder’s page is rendered.', <>The page’s <code>data</code>.</>],
        [<code>head(req, parent)</code>, 'After loaders finish, to build the page title and meta tags.', <>A <a href="#head"><code>Head</code></a> object.</>],
      ]}
    />
    <p>
      All three can be sync or <code>async</code>, and can live alongside <a href="/technology/kit/actions">actions</a> and{' '}
      <a href="/technology/kit/api">API methods</a> in the same file. Here is a notebook layout and note page working
      together:
    </p>
    <Code lang="text" code={`src/
  layout.tsx
  handler.ts              layout() and head() for every page
  notebooks/[book]/
    layout.tsx
    handler.ts            layout(): loads the notebook
    [id]/
      page.tsx            /notebooks/:book/:id
      handler.ts          page() and head() for one note`} />
    <Code lang="ts" title="src/notebooks/[book]/handler.ts" code={`import { Missing, type Request } from 'ajo-kit'
import { db } from '../../database'

export async function layout(req: Request) {
  const notebook = await db()
    .selectFrom('notebooks')
    .select(['id', 'title'])
    .where('slug', '=', req.params.book)
    .executeTakeFirst()

  if (!notebook) throw new Missing('Notebook not found')

  return { notebook }
}`} />
    <Code lang="ts" title="src/notebooks/[book]/[id]/handler.ts" code={`import { Missing, type Head, type Parent, type Request } from 'ajo-kit'
import { db } from '../../../database'

type Notebook = { id: number; title: string }
type Note = { id: number; title: string; text: string }

export async function page(req: Request, parent: Parent) {
  const { notebook } = await parent() as { notebook: Notebook }

  const note = await db()
    .selectFrom('notes')
    .select(['id', 'title', 'text'])
    .where('notebook', '=', notebook.id)
    .where('id', '=', Number(req.params.id))
    .executeTakeFirst()

  if (!note) throw new Missing('Note not found')

  return { note }
}

export async function head(_req: Request, parent: Parent): Promise<Head> {
  const { note } = await parent() as { note: Note }

  return {
    title: note.title + ' · Notes',
    meta: [{ name: 'description', content: note.text.slice(0, 150) }],
  }
}`} />
    <Code lang="tsx" title="src/notebooks/[book]/[id]/page.tsx" code={`import type { PageArgs } from 'ajo-kit'

type Data = { note: { id: number; title: string; text: string } }

export default ({ data }: PageArgs<Data>) => !data ? null : (
  <article>
    <h1>{data.note.title}</h1>
    <p>{data.note.text}</p>
  </article>
)`} />

    <H2 id="levels">Each component gets its own slice of data</H2>
    <p>
      For <code>/notebooks/work/42</code>, Kit keeps each level’s data neatly separated so layouts and pages never step
      on each other’s keys:
    </p>
    <Table
      head={['Component', 'Receives as data']}
      rows={[
        [<code>src/layout.tsx</code>, <>Result of <code>layout()</code> in <code>src/handler.ts</code></>],
        [<code>src/notebooks/[book]/layout.tsx</code>, <code>{'{ notebook }'}</code>],
        [<code>src/notebooks/[book]/[id]/page.tsx</code>, <code>{'{ note }'}</code>],
      ]}
    />
    <p>
      A <code>layout()</code> export only runs when that folder actually has a <code>layout.tsx</code>. Levels with no
      loader simply receive <code>{'{}'}</code>.
    </p>

    <H2 id="parent">Avoid duplicate queries with parent()</H2>
    <p>
      Calling <code>await parent()</code> returns a shallow merge of every ancestor layout’s data (deeper layouts win on
      matching keys). In the example above, the note loader reuses <code>notebook.id</code> that the layout already
      looked up and verified, without querying twice or sending duplicate JSON to the browser. If an ancestor loader
      threw an error, <code>parent()</code> rejects with that same error.
    </p>

    <H2 id="order">Execution order</H2>
    <ol>
      <li>Every <code>wares.ts</code> along the path runs first, outermost to innermost.</li>
      <li>All layout loaders start in parallel (any loader calling <code>await parent()</code> waits for layouts above it).</li>
      <li>Once layouts finish, <code>page()</code> runs.</li>
      <li>All <code>head()</code> functions run in parallel and merge.</li>
    </ol>
    <p>
      The first loader to throw ends the request immediately. Keep layout loaders lightweight, because every page under
      a layout waits for it.
    </p>

    <H2 id="head">Setting page titles and meta tags with head()</H2>
    <Code lang="ts" code={`type Head = {
  title?: string
  meta?: (
    | { name: string; content: string }
    | { property: string; content: string }
  )[]
  link?: { rel: string; href: string; [key: string]: string | undefined }[]
}`} />
    <p>
      Kit merges <code>head()</code> from outermost layout down to the page: the deepest non-empty <code>title</code>{' '}
      wins, <code>meta</code> replaces by <code>name</code>/<code>property</code>, <code>link</code> replaces by{' '}
      <code>rel</code>, and new keys accumulate. Inside <code>head()</code>, <code>await parent()</code> gives you that
      same level’s loader data (a folder with both a layout and page runs its <code>head()</code> once, for the page).
    </p>
    <Code lang="ts" title="src/handler.ts" code={`import type { Head, Request } from 'ajo-kit'

export function layout(req: Request) {
  return { path: req.path }
}

export function head(): Head {
  return {
    title: 'Notes',
    meta: [{ name: 'description', content: 'A small private notebook.' }],
    link: [{ rel: 'icon', href: '/favicon.svg' }],
  }
}`} />
    <p>
      On the server, Kit injects these escaped tags at the <code>ssr:head</code> slot in <code>index.html</code>. On
      client navigation, Kit swaps only the tags inside that slot, leaving static tags like your viewport and
      stylesheets untouched.
    </p>

    <H2 id="errors">Throwing HTTP errors</H2>
    <p>
      Throw any of these classes from <code>ajo-kit</code> in a loader, <code>head()</code>, action, middleware, or API
      handler to stop immediately with the right HTTP status:
    </p>
    <Table
      head={['Class', 'Status', 'Default message']}
      rows={[
        [<code>Missing(message?)</code>, '404', 'Page not found'],
        [<code>Forbidden(message?)</code>, '403', 'Access denied'],
        [<code>Denied(message?)</code>, '401', 'Authentication required'],
        [<code>Invalid(fields, message?)</code>, '400', <>Validation failed; see <a href="/technology/kit/actions#errors">Actions</a></>],
        [<code>Failure(status, message)</code>, 'Any', ''],
      ]}
    />
    <p>
      Any other thrown error with a numeric 400 to 599 <code>status</code>/<code>statusCode</code> keeps its status;
      everything else becomes a <code>500</code> logged on the server. Pages render with <code>error</code> (see{' '}
      <a href="/technology/kit/routing#errors">Routing</a>); <code>/api/</code> routes return JSON (see{' '}
      <a href="/technology/kit/api#errors">API routes</a>).
    </p>
    <Note kind="caution" title="Keep 4xx error messages safe for users">
      <p>
        Messages on 4xx errors go straight to the browser, so write them for humans and never include secrets or stack
        details. In production, all 500+ messages become “Internal Server Error” automatically (dev mode includes stack
        traces).
      </p>
    </Note>
    <p>
      Need to redirect before loaders run (for example, sending logged-out users to <code>/login</code>)? Put redirects
      in <a href="/technology/kit/api#middleware">middleware</a> using guards from{' '}
      <a href="/technology/kit/packages/auth">ajo-kit-auth</a>.
    </p>

    <H2 id="request">What is on the Request object</H2>
    <p>Loaders, actions, API handlers, and middleware all receive the exact same <code>Request</code> type:</p>
    <Table
      head={['Field', 'Contents']}
      rows={[
        [<code>method</code>, 'Upper-case HTTP method (GET, POST, etc.).'],
        [<code>path</code>, 'URL path without query string or fragment.'],
        [<code>originalUrl</code>, 'The request target, with its query string.'],
        [<code>params</code>, 'Decoded route parameters as strings.'],
        [<code>query</code>, 'Parsed query string (repeated keys become string arrays).'],
        [<code>headers</code>, 'Request headers with lower-case keys.'],
        [<code>body</code>, <>Parsed JSON body (or form fields in actions); <code>{'{}'}</code> if empty. See <a href="/technology/kit/actions#body">Actions</a>.</>],
        [<code>read(limit)</code>, <>Reads raw request bytes; fails with <code>413</code> if larger than <code>limit</code>.</>],
        [<code>remoteAddress</code>, <>Peer IP address. Use <code>ip(req)</code> to respect <code>TRUST_PROXY</code>.</>],
        [<><code>user</code>, <code>session</code>, <code>token</code></>, <>Populated by auth middleware such as <a href="/technology/kit/packages/auth">ajo-kit-auth</a>.</>],
        [<code>scope</code>, <>Optional cache partition set by middleware; see <a href="/technology/kit/live">Live updates</a>.</>],
        [<code>track(topic)</code>, <>Marks live topics read by this route. Call as <code>req.track?.('notes')</code> (present only inside loaders).</>],
      ]}
    />

    <H2 id="payloads">How data travels to the browser (and why revisits are fast)</H2>
    <p>
      Your loaders power both full HTML loads and fast client navigations automatically:
    </p>
    <ul>
      <li>
        <strong>First visit or reload:</strong> Kit runs loaders on the server, renders HTML into <code>index.html</code>,
        and embeds the JSON payload so the browser resumes without fetching again.
      </li>
      <li>
        <strong>Client navigation:</strong> Kit fetches the same URL with <code>Accept: application/json</code> and
        receives <code>data</code>, <code>head</code>, a content <code>hash</code>, tracked <code>topics</code> /{' '}
        <code>versions</code>, and the cache <code>scope</code>.
      </li>
      <li>
        <strong>Smart 304s:</strong> the browser caches up to 50 recent routes (5 minutes) in memory and sends{' '}
        <code>X-Have</code> on revisit. If nothing changed, the server returns <code>304 Not Modified</code> (and when
        tracked topics have not changed, skips running loaders altogether after middleware). Route payloads always send{' '}
        <code>Cache-Control: no-store</code> and <code>Vary: Accept, Cookie</code>.
      </li>
    </ul>
    <Note kind="caution" title="Return plain JSON values">
      <p>
        Loader data always travels as JSON, so return strings, numbers, booleans, arrays, and plain objects. A{' '}
        <code>Date</code> object, for example, arrives in the browser as an ISO string.
      </p>
    </Note>

    <Cards items={[
      ['/technology/kit/actions', 'Actions', 'Handle form writes, Valibot validation, and live emits.'],
      ['/technology/kit/live', 'Live updates', 'Keep open tabs in sync with req.track() and action.emit().'],
      ['/technology/kit/database', 'Database', 'Query SQLite cleanly with typed Kysely queries.'],
    ]} />

    <Source href="https://github.com/cristianfalcone/ajo/blob/main/packages/ajo-kit/README.md" />
  </>
)
