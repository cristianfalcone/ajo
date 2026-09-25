import { Cards, Code, H2, H3, Note, Source, Table } from '../../ui'

export default () => (
  <>
    <p>
      Pages and actions serve the browser. When another program needs the same data, such as a script, a mobile
      client or a webhook, a route’s <code>handler.ts</code> can also answer plain HTTP methods under{' '}
      <code>/api</code>. This page covers those handlers, the response and request helpers, middleware in{' '}
      <code>wares.ts</code>, and the startup hook the engine runs before it accepts requests.
    </p>

    <H2 id="handlers">Method handlers</H2>
    <p>
      The <code>default</code> export of a <code>handler.ts</code> maps HTTP methods to functions. Kit mounts them at{' '}
      <code>/api/</code> followed by the route’s URL pattern, so this file answers <code>GET</code> and{' '}
      <code>POST</code> on <code>/api/notes</code>, next to the <code>/notes</code> page it may also serve.
    </p>
    <Code lang="ts" title="src/notes/handler.ts" code={`import type { Request, Response } from 'ajo-kit'
import { emit, send } from 'ajo-kit/server'
import { maxLength, minLength, object, parse, pipe, string, trim } from 'ajo-kit/validate'
import { db } from '../database'

const Note = object({
  title: pipe(string(), trim(), minLength(1), maxLength(120)),
  body: string(),
})

export default {
  async get(_req: Request, res: Response) {
    const notes = await db()
      .selectFrom('notes')
      .select(['id', 'title', 'created'])
      .orderBy('id', 'desc')
      .limit(50)
      .execute()

    send(res, 200, { notes })
  },

  async post(req: Request, res: Response) {
    const input = parse(Note, req.body)
    const note = await db()
      .insertInto('notes')
      .values(input)
      .returning(['id', 'title', 'created'])
      .executeTakeFirstOrThrow()

    emit('notes')
    send(res, 201, note)
  },
}`} />
    <p>
      Dynamic segments become parameters, and route groups stay out of the URL, exactly as they do for pages.
    </p>
    <Table
      head={['File', 'Endpoint']}
      rows={[
        [<code>src/notes/handler.ts</code>, <code>/api/notes</code>],
        [<code>src/notes/[id]/handler.ts</code>, <><code>/api/notes/:id</code> with <code>req.params.id</code></>],
        [<code>src/(app)/tokens/handler.ts</code>, <code>/api/tokens</code>],
        [<code>src/files/[...]/handler.ts</code>, <><code>/api/files/*</code> with <code>req.params['*']</code></>],
      ]}
    />
    <Code lang="ts" title="src/notes/[id]/handler.ts" code={`import { Missing, type Request, type Response } from 'ajo-kit'
import { emit, send } from 'ajo-kit/server'
import { db } from '../../database'

export default {
  async delete(req: Request, res: Response) {
    const id = Number(req.params.id)
    const deleted = await db()
      .deleteFrom('notes')
      .where('id', '=', id)
      .returning('id')
      .executeTakeFirst()

    if (!deleted) throw new Missing('Note not found')

    emit('notes')
    send(res, 200, { deleted: id })
  },
}`} />
    <p>A few rules keep these handlers predictable:</p>
    <ul>
      <li>
        The supported keys are <code>get</code>, <code>post</code>, <code>put</code>, <code>patch</code>,{' '}
        <code>delete</code>, <code>options</code> and <code>head</code>. A <code>get</code> handler also answers{' '}
        <code>HEAD</code> requests; the body is dropped.
      </li>
      <li>
        A method handler owns its response. Kit ignores the return value, so every path must write a response,
        normally with <code>send()</code>, or throw.
      </li>
      <li>
        The named <code>head()</code> export of a handler is the document head loader. The HTTP <code>HEAD</code>{' '}
        method is the <code>head</code> key of the default export. They do not interact.
      </li>
      <li>
        One <code>handler.ts</code> can hold <a href="/docs/kit/loaders">loaders</a>,{' '}
        <a href="/docs/kit/actions">actions</a> and a default export side by side.
      </li>
    </ul>
    <p>
      API writes broadcast with the server-level <code>emit()</code>, which revalidates live pages that track the topic
      but never adds anything to a response. <a href="/docs/kit/live">Live updates</a> explains the difference from{' '}
      <code>action.emit()</code>.
    </p>

    <H2 id="send">Writing a response</H2>
    <p>
      <code>send(res, code = 200, data = '', headers = {'{}'})</code> from <code>ajo-kit/server</code> applies the
      headers you pass, serializes <code>data</code>, sets <code>Content-Length</code> and ends the response.
    </p>
    <Table
      head={['data', 'Body', 'Default Content-Type']}
      rows={[
        ['Object or array', <code>JSON.stringify(data)</code>, <code>application/json; charset=utf-8</code>],
        [<code>Uint8Array</code>, 'The bytes as given', <code>application/octet-stream</code>],
        ['Any other truthy value', <code>String(data)</code>, <code>text/plain</code>],
        ['Empty', 'The status text, such as “Not Found”, or the code itself', <code>text/plain</code>],
      ]}
    />
    <p>
      A <code>Content-Type</code> that is already set, or passed in <code>headers</code>, wins over the default:
    </p>
    <Code lang="ts" code={`send(res, 200, csv, { 'Content-Type': 'text/csv; charset=utf-8' })`} />

    <H2 id="request">The request</H2>
    <p>
      Handlers receive the same host-neutral request under <code>kit dev</code> and on the engine. The fields you will
      use most:
    </p>
    <Table
      head={['Field', 'Contents']}
      rows={[
        [<code>method</code>, 'Upper-case HTTP method.'],
        [<code>path</code>, 'The path without the query string.'],
        [<code>originalUrl</code>, 'The request target, including the query string.'],
        [<code>query</code>, 'Query parameters. A repeated key becomes an array of strings.'],
        [<code>params</code>, 'Values of dynamic segments.'],
        [<code>headers</code>, 'Request headers with lower-case names.'],
        [<code>body</code>, <>In actions and API handlers, the parsed JSON body, or <code>{'{}'}</code> when there is none.</>],
        [<><code>user</code>, <code>session</code>, <code>token</code></>, <>Set by authentication middleware such as <a href="/docs/packages/auth">ajo-kit-auth</a>.</>],
      ]}
    />
    <p>
      API handlers and page actions parse the body as JSON when its <code>Content-Type</code> is JSON or absent. Other
      content types are not parsed and leave <code>req.body</code> empty. The limit is 100 KiB: a larger body fails with{' '}
      <code>413</code> “Content Too Large”, and malformed JSON with <code>422</code> “Invalid content”. Page{' '}
      <code>GET</code> requests never parse a body.
    </p>

    <H2 id="helpers">Request helpers</H2>
    <p>These helpers come from <code>ajo-kit</code> and work in loaders, actions, middleware and API handlers.</p>
    <Table
      head={['Export', 'Behavior']}
      rows={[
        [<code>ajax(req)</code>, <>True when the <code>Accept</code> header includes <code>application/json</code>.</>],
        [<code>api(req)</code>, <>True when the path starts with <code>/api/</code>.</>],
        [<code>ip(req)</code>, <>The client address from the connection. With <code>TRUST_PROXY=1</code> or <code>true</code>, the first valid <code>X-Forwarded-For</code> entry instead. Loopback becomes <code>localhost</code>; an unavailable address is <code>unknown</code>.</>],
        [<code>origin(req)</code>, <>The canonical application origin: <code>APP_URL</code>’s origin when set. Without it, development uses the <code>Host</code> header, and production fails closed for non-local hosts. <code>X-Forwarded-Proto</code> counts only with <code>TRUST_PROXY</code>. Use it for links that leave the request, such as email.</>],
        [<code>requestOrigin(req)</code>, <>The origin of this exact request, after checking its <code>Host</code> against the canonical origin or the host’s managed origin list. A host outside that list fails with <code>421</code>. Use it when a form or redirect must stay on the address the visitor used.</>],
        [<code>locale</code>, <>The fixed server rendering locale, <code>'en-US'</code>.</>],
        [<code>date(iso, options?)</code>, <>Formats an ISO timestamp in that locale, by default as <code>Sep 25, 2026</code>.</>],
        [<code>normalize(error)</code>, <>Turns any thrown value into a <code>Failure</code>, keeping a <code>status</code> or <code>statusCode</code> from 400 to 599 and using 500 otherwise.</>],
      ]}
    />
    <p>
      Adding origins does not redirect requests or share cookies, sessions or passkeys between them. Managed origins are
      covered in <a href="/docs/kit/build#environment">Build and configuration</a>.
    </p>

    <H2 id="errors">Errors</H2>
    <p>
      Throw an HTTP error from any handler, loader, action or middleware. Kit catches it and answers with its status.
    </p>
    <Table
      head={['Class', 'Status', 'Default message']}
      rows={[
        [<code>new Failure(status, message)</code>, 'Any', '—'],
        [<code>new Missing(message?)</code>, '404', 'Page not found'],
        [<code>new Forbidden(message?)</code>, '403', 'Access denied'],
        [<code>new Denied(message?)</code>, '401', 'Authentication required'],
        [<code>new Invalid(fields, message?)</code>, '400', <>Validation failed, with per-field messages. <code>parse()</code> from <code>ajo-kit/validate</code> throws it.</>],
      ]}
    />
    <p>
      Under <code>/api/</code> an error becomes a JSON body such as <code>{'{ "message": "Note not found", "status": 404 }'}</code>,
      plus <code>fields</code> for <code>Invalid</code>. Page requests render the error route instead, or return{' '}
      <code>{'{ "error": … }'}</code> when the client asked for route data. An unmatched <code>/api/</code> path
      answers <code>404</code> in the same JSON shape.
    </p>
    <Note kind="caution" title="What reaches the client">
      <p>
        In production, any status of 500 or above is serialized as “Internal Server Error”. A thrown value that is not a{' '}
        <code>Failure</code> and ends as a 5xx is also logged on the server. Messages of 4xx errors stay public, so never
        put secrets or internal details in them. The development server adds the stack trace.
      </p>
    </Note>

    <H2 id="middleware">Middleware</H2>
    <p>
      A <code>wares.ts</code> file exports one middleware or an array of them. Kit collects the files of every ancestor
      directory, outermost first, and runs them in order. This is where authentication and subtree-wide checks belong,
      because page loads, actions and API handlers under that directory all pass through the same chain.
    </p>
    <Code lang="ts" title="src/wares.ts" code={`import type { Middleware } from 'ajo-kit'
import { configure, wares } from 'ajo-kit-auth'
import { db } from './database'

configure(() => db())

export default [wares.session(), wares.csrf] satisfies Middleware[]`} />
    <Code lang="ts" title="src/notes/wares.ts" code={`import { Denied, type Middleware } from 'ajo-kit'

const signedIn: Middleware = (req, _res, next) => {
  if (!req.user) throw new Denied()
  next()
}

export default signedIn`} />
    <ul>
      <li>
        A middleware receives <code>(req, res, next)</code> and may be async. Call <code>next()</code> to continue.
        Throwing or calling <code>next(error)</code> hands the error to Kit; ending the response stops the chain.
      </li>
      <li>
        Route groups count as directories: <code>src/(app)/wares.ts</code> covers everything inside{' '}
        <code>(app)</code> without the group appearing in any URL.
      </li>
      <li>
        On a page load, middleware runs before the loaders and before a cached route can be confirmed. On actions and
        API calls it runs after the JSON body is parsed.
      </li>
      <li>
        Live connections run the route’s middleware again before every update, so a revoked session stops receiving
        data. See <a href="/docs/kit/live#stream">the live stream</a>.
      </li>
    </ul>
    <p>
      The authentication package provides ready-made guards such as <code>protect()</code> and <code>auth()</code>;
      prefer them to hand-written checks. <a href="/docs/packages/auth">Authentication</a> describes them, including
      bearer tokens for <code>/api/*</code> and CSRF protection for cookie requests.
    </p>

    <H2 id="bootstrap">The bootstrap hook</H2>
    <p>
      The root <code>src/wares.ts</code> may also export <code>bootstrap</code>, a function the engine awaits once at
      startup. Use it for idempotent setup that needs the migrated database.
    </p>
    <Code lang="ts" title="src/wares.ts" code={`import type { Bootstrap, Middleware } from 'ajo-kit'
import type { Database } from './database'

export const bootstrap: Bootstrap<Database> = async ({ db }) => {
  const existing = await db.selectFrom('notes').select('id').limit(1).executeTakeFirst()
  if (!existing) await db.insertInto('notes').values({ title: 'Welcome', body: 'Your first note.' }).execute()
}

export default [] satisfies Middleware[]`} />
    <Code lang="ts" code={`type Bootstrap<Database = any> = (context: {
  db: Kysely<Database>
  config: Readonly<{ database: string; host: string; port: number }>
}) => Promise<void>`} />
    <H3 id="bootstrap-order">When it runs</H3>
    <ul>
      <li>
        The engine validates its environment, runs the artifact’s compiled migrations, awaits <code>bootstrap</code>,
        then creates the request handler and opens the listener.
      </li>
      <li>
        <code>config</code> carries the configured <code>DATABASE_PATH</code> (default <code>./database.sqlite</code>),{' '}
        <code>HOST</code> (default <code>0.0.0.0</code>) and <code>PORT</code> (default <code>8080</code>).
      </li>
      <li>
        It runs on every start, so it must be safe to repeat. A rejection is fatal: the engine closes the database and
        does not start.
      </li>
      <li>
        It is an engine-only hook. <code>kit dev</code> does not call it; use <a href="/docs/kit/database#migrations">migrations</a>{' '}
        and <a href="/docs/kit/database#seeds">seeds</a> for local data.
      </li>
      <li>
        Exporting <code>bootstrap</code> marks the build as needing a data root, like importing the database module does.
      </li>
    </ul>

    <Cards items={[
      ['/docs/kit/actions', 'Actions', 'Handle browser writes with route actions and validation.'],
      ['/docs/kit/live', 'Live updates', 'Track topics and emit them after writes.'],
      ['/docs/kit/database', 'Database', 'Queries, migrations and data on disk.'],
      ['/docs/packages/auth', 'Authentication', 'Sessions, tokens, CSRF and guards.'],
    ]} />
    <Source href="https://github.com/cristianfalcone/ajo-kit/blob/main/packages/ajo-kit/README.md" label="ajo-kit README" />
  </>
)
