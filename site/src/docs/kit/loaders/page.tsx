import { Cards, Code, H2, Note, Source, Table } from '../../ui'

export default () => (
  <>
    <p>
      A <code>handler.ts</code> next to a page or layout holds its server code. Kit keeps these modules out of the browser
      bundle, so a loader can query the database, read secrets and check permissions. Whatever it returns becomes the
      {' '}<code>data</code> argument of the matching component, on the first request and on every navigation after it.
    </p>

    <H2 id="exports">Loader exports</H2>
    <Table
      head={['Export', 'Runs for', 'Returns']}
      rows={[
        [<code>layout(req, parent)</code>, <>Every page in or below this directory, when the directory has a <code>layout.tsx</code></>, <>The layout’s <code>data</code></>],
        [<code>page(req, parent)</code>, <>The page in this directory</>, <>The page’s <code>data</code></>],
        [<code>head(req, parent)</code>, 'Its own level, after all loaders have finished', <>A <a href="#head"><code>Head</code></a> object</>],
      ]}
    />
    <p>
      Each may be synchronous or <code>async</code>. The same file can also export <a href="/docs/kit/actions">actions</a> and
      {' '}<a href="/docs/kit/api">API methods</a>. Take a notebook application where each note lives in a notebook:
    </p>
    <Code lang="text" code={`src/
  layout.tsx
  handler.ts              layout() and head() for every page
  notebooks/[book]/
    layout.tsx
    handler.ts            layout(): the notebook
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

    <H2 id="levels">One data object per level</H2>
    <p>
      Route data is an array ordered from the outermost layout to the page, and each component receives its own entry.
      For <code>/notebooks/work/42</code>:
    </p>
    <Table
      head={['Component', 'Receives as data']}
      rows={[
        [<code>src/layout.tsx</code>, <>The result of <code>layout()</code> in <code>src/handler.ts</code></>],
        [<code>src/notebooks/[book]/layout.tsx</code>, <code>{'{ notebook }'}</code>],
        [<code>src/notebooks/[book]/[id]/page.tsx</code>, <code>{'{ note }'}</code>],
      ]}
    />
    <p>
      Only directories with a <code>layout.tsx</code> take a place in the array; a <code>layout()</code> export in a
      directory without one never runs. A level with a component but no loader receives <code>{'{}'}</code>.
    </p>

    <H2 id="parent">Ancestor data with parent()</H2>
    <p>
      <code>parent()</code> returns a promise of the merged data of every layout above the loader. The objects are merged
      shallowly from the outside in, so a deeper layout’s key replaces an outer key with the same name. In a
      {' '}<code>layout()</code> loader it covers the layouts above that one; in <code>page()</code> it covers all of them. If
      one of those loaders failed, <code>parent()</code> rejects with its error.
    </p>
    <p>
      Use it where it removes a real duplicate read. Above, the notebook layout has already looked up and checked the
      notebook, so the page reuses its <code>id</code> instead of querying again. Reading through <code>parent()</code>{' '}
      sends nothing extra to the browser; each level returns only what its own component needs.
    </p>

    <H2 id="order">When loaders run</H2>
    <p>For each route request Kit:</p>
    <ol>
      <li>runs the middleware from every <code>wares.ts</code> on the path, outermost first;</li>
      <li>starts every layout loader at once. A loader that awaits <code>parent()</code> waits for the layouts above it; one that doesn’t runs independently;</li>
      <li>runs the page loader once all layout loaders have resolved, so its <code>parent()</code> resolves right away;</li>
      <li>runs every <code>head()</code> in parallel and merges the results.</li>
    </ol>
    <p>
      The first loader that throws ends the request with its error. Because the page loader waits for the layouts, a slow
      layout loader delays every page below it; keep layout loaders to data that is truly shared.
    </p>

    <H2 id="head">Document head</H2>
    <Code lang="ts" code={`type Head = {
  title?: string
  meta?: (
    | { name: string; content: string }
    | { property: string; content: string }
    | { httpEquiv: string; content: string }
  )[]
  link?: { rel: string; href: string; [key: string]: string | undefined }[]
}`} />
    <p>Kit merges the heads of every layout, outermost first, and then the page:</p>
    <ul>
      <li>the last non-empty <code>title</code> wins;</li>
      <li>
        <code>meta</code> entries are keyed by <code>name</code>, <code>property</code> or <code>httpEquiv</code>, and
        {' '}<code>link</code> entries by <code>rel</code>. A later entry with the same key replaces the earlier one in place;
      </li>
      <li>entries with new keys accumulate.</li>
    </ul>
    <p>
      In <code>head()</code>, <code>parent()</code> returns the data that the same level’s loader produced: the
      {' '}<code>layout()</code> result for a layout’s head, the <code>page()</code> result for the page’s head. A title can
      reuse what the loader already read, as the note’s head does above.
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
      For a note, the merged head has the note’s title and description and keeps the icon. On the server, Kit renders it
      into the <code>ssr:head</code> slot. On client navigation it sets <code>document.title</code> and updates or inserts
      the meta and link tags the new head names.
    </p>
    <Note kind="caution">
      <p>
        Client navigation does not remove tags that the new route doesn’t name, so give every key you use a default in
        the root layout’s <code>head()</code>. And because links are keyed by <code>rel</code> alone, a head holds one link
        per <code>rel</code> value.
      </p>
    </Note>

    <H2 id="errors">Throwing errors</H2>
    <p>
      Throw from a loader, <code>head()</code>, an action, middleware or an API handler to stop and answer with a
      status:
    </p>
    <Table
      head={['Class', 'Status', 'Default message']}
      rows={[
        [<code>Missing(message?)</code>, '404', 'Page not found'],
        [<code>Forbidden(message?)</code>, '403', 'Access denied'],
        [<code>Denied(message?)</code>, '401', 'Authentication required'],
        [<code>Invalid(fields, message?)</code>, '400', <>Validation failed; see <a href="/docs/kit/actions#errors">Actions</a></>],
        [<code>Failure(status, message)</code>, 'Any', ''],
      ]}
    />
    <p>
      All are exported from <code>ajo-kit</code> and extend <code>Failure</code>. Anything else is converted by
      {' '}<code>normalize()</code>: an error with a numeric <code>status</code> or <code>statusCode</code> between 400 and 599
      keeps it, and everything else becomes a 500 that the server logs. The route then renders with <code>error</code>{' '}
      instead of <code>data</code>, as described in <a href="/docs/kit/routing#errors">Routing</a>; under{' '}
      <code>/api/</code> the error becomes a <a href="/docs/kit/api#errors">JSON body</a>.
    </p>
    <Note kind="caution" title="What reaches the client">
      <p>
        Messages below 500 reach the browser as written, so write them for people and never put secrets or internal
        details in them. In production, messages of 500 and above are replaced with “Internal Server Error” in JSON
        responses and in the page state. The development server adds the stack trace.
      </p>
    </Note>
    <p>
      Loaders do not redirect. A redirect decided before the loaders belongs in middleware: the guards in
      {' '}<a href="/docs/packages/auth">ajo-kit-auth</a> answer a document request with a <code>302</code> and a navigation
      request with a <code>{'{ redirect }'}</code> body, which the client follows. See
      {' '}<a href="/docs/kit/api">API routes and middleware</a>.
    </p>

    <H2 id="request">The request</H2>
    <p>Loaders, actions and middleware receive the same <code>Request</code> object, typed by <code>ajo-kit</code>.</p>
    <Table
      head={['Field', 'Contents']}
      rows={[
        [<code>method</code>, 'The HTTP method, upper-case.'],
        [<code>path</code>, 'The path, without query string or fragment.'],
        [<code>originalUrl</code>, 'The request target, with its query string.'],
        [<code>params</code>, 'Decoded route parameters, as strings.'],
        [<code>query</code>, 'The parsed query string. A repeated key becomes an array of strings.'],
        [<code>headers</code>, 'Request headers, with lower-case names.'],
        [<code>body</code>, <>In actions and API handlers, the parsed JSON body, or <code>{'{}'}</code> when there is none. <a href="/docs/kit/actions#body">Actions</a> describes how it is read.</>],
        [<code>read(limit)</code>, <>Reads the raw body as bytes and fails with <code>413</code> past <code>limit</code> bytes.</>],
        [<code>remoteAddress</code>, <>The peer address. <code>ip(req)</code> resolves the client address, trusting forwarded headers only when <code>TRUST_PROXY</code> is set.</>],
        [<><code>user</code>, <code>session</code>, <code>token</code></>, <>Set by authentication middleware such as <a href="/docs/packages/auth">ajo-kit-auth</a>.</>],
        [<code>scope</code>, <>An optional route-cache partition set by middleware; see <a href="/docs/kit/live">Live updates</a>.</>],
        [<code>track(topic)</code>, <>Records the live topics this route reads. Defined only while route loaders run, so call it as <code>req.track?.('notes')</code>.</>],
      ]}
    />
    <p>Other fields on the type are for Kit’s own use.</p>

    <H2 id="payloads">How data reaches the page</H2>
    <p>The same loaders serve two kinds of request.</p>
    <p>
      A <strong>document request</strong>, such as a first visit or a reload, runs middleware and loaders, renders the route
      on the server and fills the slots of <code>index.html</code>: the merged head, the route state in a JSON script tag,
      and the markup. The client continues from that state without requesting the route again.
    </p>
    <p>
      A <strong>navigation request</strong> comes from the client router. It fetches the same URL with
      {' '}<code>Accept: application/json</code> and receives an object with the route’s <code>data</code> array,
      its merged <code>head</code>, a <code>hash</code>, the tracked <code>topics</code> with their <code>versions</code>,
      and the cache <code>scope</code>.
    </p>
    <p>
      The <code>hash</code> is a digest of the route’s head and data. The client keeps recently visited routes in a small
      in-memory cache (50 entries, for five minutes) and sends the hash back in an <code>X-Have</code> header when it
      returns to one. If the loaders produce the same payload, the server answers <code>304 Not Modified</code> without a
      body. When the route tracks topics and none has changed since, the server can answer <code>304</code> without running
      the loaders at all; middleware still runs first. Route responses carry <code>Cache-Control: no-store</code> and
      {' '}<code>Vary: Accept, Cookie</code>. <a href="/docs/kit/live">Live updates</a> covers topics, versions and the cache
      scope.
    </p>
    <Note kind="caution" title="Return plain JSON">
      <p>
        The state embedded in the first document uses a serializer that can carry values such as <code>Date</code>, but
        navigation, action and live responses are plain JSON. A <code>Date</code> would become a string after the first
        navigation, so return strings and numbers.
      </p>
    </Note>

    <Cards items={[
      ['/docs/kit/actions', 'Actions', 'Handle writes and validate input.'],
      ['/docs/kit/live', 'Live updates', 'Track topics and refresh routes when data changes.'],
      ['/docs/kit/database', 'Database', 'Query SQLite through Kysely.'],
    ]} />

    <Source href="https://github.com/cristianfalcone/ajo-kit/blob/main/packages/ajo-kit/README.md" />
  </>
)
