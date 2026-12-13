import { Cards, Code, H2, H3, Source, Table } from '../../../docs/ui'

export default () => (
  <>
    <p>
      Need a clean JSON API for scripts, mobile clients, or webhooks alongside your web pages? Export a{' '}
      <code>default</code> object of HTTP methods from any <code>handler.ts</code> and Kit automatically mounts it
      under <code>/api</code>, sharing the exact same route folders, middleware, and error handling as your pages.
    </p>

    <H2 id="handlers">Define /api endpoints</H2>
    <p>
      A <code>default</code> export in <code>src/notes/handler.ts</code> serves <code>/api/notes</code> right beside
      your <code>/notes</code> page (and can live in the same file as your loaders and actions):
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
    <p>Dynamic segments and route groups follow the exact same folder rules as pages:</p>
    <Table
      head={['File', 'Endpoint']}
      rows={[
        [<code>src/notes/handler.ts</code>, <code>/api/notes</code>],
        [<code>src/notes/[id]/handler.ts</code>, <><code>/api/notes/:id</code> (<code>req.params.id</code>)</>],
        [<code>src/(app)/tokens/handler.ts</code>, <code>/api/tokens</code>],
        [<code>src/files/[...]/handler.ts</code>, <><code>/api/files/*</code> (<code>req.params['*']</code>)</>],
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
    <p>Key rules for method handlers:</p>
    <ul>
      <li><strong>Supported methods:</strong> <code>get</code>, <code>post</code>, <code>put</code>, <code>patch</code>, <code>delete</code>, <code>options</code>, and <code>head</code> (a <code>get</code> handler also serves <code>HEAD</code> automatically without a body).</li>
      <li><strong>Always send or throw:</strong> Kit ignores return values in API handlers, so finish every branch with <code>send()</code> or throw an error.</li>
      <li><strong>No collision with page head():</strong> the named <code>head()</code> loader and the <code>default.head</code> HTTP handler are completely separate.</li>
      <li><strong>Live broadcasts:</strong> call <code>emit()</code> from <code>ajo-kit/server</code> after writes so open browser pages refresh automatically (<a href="/technology/kit/live">Live updates</a>).</li>
    </ul>

    <H2 id="send">Responding cleanly with send()</H2>
    <p>
      <code>send(res, code = 200, data = '', headers = {'{}'})</code> from <code>ajo-kit/server</code> serializes your
      data, sets <code>Content-Type</code> and <code>Content-Length</code>, and ends the response:
    </p>
    <Table
      head={['data', 'Response body', 'Default Content-Type']}
      rows={[
        ['Object or array', <code>JSON.stringify(data)</code>, <code>application/json; charset=utf-8</code>],
        [<code>Uint8Array</code>, 'Raw bytes', <code>application/octet-stream</code>],
        ['String or other value', <code>String(data)</code>, <code>text/plain</code>],
        ['Empty', 'HTTP status text (e.g. “Not Found”)', <code>text/plain</code>],
      ]}
    />
    <Code lang="ts" code={`send(res, 200, csv, { 'Content-Type': 'text/csv; charset=utf-8' })`} />

    <H2 id="request">Request parsing</H2>
    <p>
      API handlers receive the same <code>Request</code> object as loaders (<a href="/technology/kit/loaders#request">Loaders</a>).
      JSON bodies (or bodies without a <code>Content-Type</code>) parse into <code>req.body</code> under the same size
      limit as <a href="/technology/kit/actions#body">actions</a>. For binary uploads, webhooks, or custom content types,
      read the raw bytes with <code>req.read(limit)</code> (which fails with <code>413</code> if exceeded).
    </p>

    <H2 id="helpers">Handy request helpers</H2>
    <p>All of these import from <code>ajo-kit</code> and work in loaders, actions, middleware, and API handlers:</p>
    <Table
      head={['Helper', 'What it returns']}
      rows={[
        [<code>ajax(req)</code>, <>True when <code>Accept</code> includes <code>application/json</code>.</>],
        [<code>api(req)</code>, <>True when the path starts with <code>/api/</code>.</>],
        [<code>ip(req)</code>, <>Client IP address (with <code>TRUST_PROXY=1</code> or <code>true</code>, reads the last valid <code>X-Forwarded-For</code> entry). Normalizes loopback to <code>localhost</code> and missing addresses to <code>unknown</code>.</>],
        [<code>origin(req)</code>, <>Canonical app origin from <code>APP_URL</code> (falls back to <code>Host</code> in dev; fails closed in production if unset; respects last <code>X-Forwarded-Proto</code> only with <code>TRUST_PROXY</code>). Use for links sent outside the app, like email.</>],
        [<code>requestOrigin(req)</code>, <>Origin of the current request after validating <code>Host</code> against <code>APP_URL</code> or the host’s managed origins list (unknown hosts fail with <code>421</code>). Use for same-origin redirects and CSRF checks.</>],
        [<code>locale</code>, <>Fixed server rendering locale: <code>'en-US'</code>.</>],
        [<code>date(iso, options?)</code>, <>Formats an ISO timestamp in that locale (default: <code>Sep 25, 2026</code>).</>],
      ]}
    />
    <p>
      Multiple custom domains stay isolated (cookies, sessions, and passkeys never cross origins); see{' '}
      <a href="/technology/server/host#origins">The host</a>.
    </p>

    <H2 id="errors">API errors as clean JSON</H2>
    <p>
      Throw the same error classes as in <a href="/technology/kit/loaders#errors">Loaders</a>. Under <code>/api/</code>,
      errors (including unmatched paths) automatically return JSON like{' '}
      <code>{'{ "message": "Note not found", "status": 404 }'}</code>, plus <code>fields</code> for{' '}
      <code>Invalid</code>.
    </p>

    <H2 id="middleware">Shared middleware with wares.ts</H2>
    <p>
      Drop a <code>wares.ts</code> file in any folder to guard every page, action, live stream, and <code>/api</code>{' '}
      route inside that folder and below. Kit collects them from outermost folder to innermost:
    </p>
    <Code lang="ts" title="src/wares.ts" code={`import type { Middleware } from 'ajo-kit'
import { wares } from 'ajo-kit-auth'

export default [wares.session(), wares.csrf] satisfies Middleware[]`} />
    <Code lang="ts" title="src/notes/wares.ts" code={`import { Denied, type Middleware } from 'ajo-kit'

const signedIn: Middleware = (req, _res, next) => {
  if (!req.user) throw new Denied()
  next()
}

export default signedIn`} />
    <ul>
      <li><strong>Signature:</strong> <code>(req, res, next)</code> (sync or async). Call <code>next()</code> to continue, throw or call <code>next(err)</code> to fail, or end <code>res</code> to stop early.</li>
      <li><strong>Route groups work too:</strong> <code>src/(app)/wares.ts</code> protects everything in <code>(app)</code> without touching URLs.</li>
      <li><strong>Always enforced:</strong> runs before loaders, before cached <code>304</code> checks, after body parsing on actions/API calls, and before every live SSE update (<a href="/technology/kit/live#stream">the live stream</a>).</li>
    </ul>
    <p>
      Prefer ready-made guards like <code>protect()</code> and <code>guest()</code> from{' '}
      <a href="/technology/kit/packages/auth">ajo-kit-auth</a> over hand-rolling auth checks.
    </p>

    <H2 id="bootstrap">Production startup hook: bootstrap</H2>
    <p>
      Export an optional <code>bootstrap</code> function from root <code>src/wares.ts</code> for idempotent startup
      work that needs the migrated database (such as seeding default roles or a welcome record in production):
    </p>
    <Code lang="ts" title="src/wares.ts" code={`import type { Bootstrap, Middleware } from 'ajo-kit'
import type { Database } from './database'

export const bootstrap: Bootstrap<Database> = async ({ db }) => {
  const existing = await db.selectFrom('notes').select('id').limit(1).executeTakeFirst()
  if (!existing) await db.insertInto('notes').values({ title: 'Welcome', body: 'Your first note.' }).execute()
}

export default [] satisfies Middleware[]`} />
    <Code lang="ts" code={`type Bootstrap<Database = any> = (context: { db: Kysely<Database> }) => Promise<void>`} />
    <H3 id="bootstrap-order">Rules for bootstrap</H3>
    <ul>
      <li><strong>Order:</strong> Ajo Engine validates env vars, runs compiled migrations, awaits <code>bootstrap</code>, and only then starts accepting HTTP requests.</li>
      <li><strong>Must be idempotent:</strong> runs on every startup; if it throws, the engine closes SQLite and refuses to start.</li>
      <li><strong>Engine only:</strong> <code>kit dev</code> does not run <code>bootstrap</code>; use <a href="/technology/kit/database#migrations">migrations</a> and <a href="/technology/kit/database#seeds">seeds</a> locally. Exporting it marks the build as requiring a data root.</li>
    </ul>

    <Cards items={[
      ['/technology/kit/actions', 'Actions', 'Handle browser form writes with validation and live updates.'],
      ['/technology/kit/live', 'Live updates', 'Push fresh route data to open tabs automatically.'],
      ['/technology/kit/database', 'Database', 'SQLite queries, migrations, and production storage.'],
      ['/technology/kit/packages/auth', 'Authentication', 'Sessions, bearer tokens, CSRF, and route guards.'],
    ]} />
    <Source href="https://github.com/cristianfalcone/ajo/blob/main/packages/ajo-kit/README.md" />
  </>
)
