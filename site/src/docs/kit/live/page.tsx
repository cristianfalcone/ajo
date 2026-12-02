import { Cards, Code, H2, H3, Note, Source, Table } from '../../ui'

export default () => (
  <>
    <p>
      A Kit page can stay current without polling and without a client-side store. Loaders name the data they read as
      topics; writes announce the topics they changed. Kit then re-runs the loaders of every open page that tracks those
      topics and sends the result over server-sent events. The same topics decide when the browser’s route cache can
      be trusted.
    </p>

    <H2 id="topics">Track and emit topics</H2>
    <p>
      A topic is a plain string you choose, such as <code>notes</code>, <code>note:42</code> or{' '}
      <code>notes:7</code> for one person’s notes. A loader calls <code>req.track?.()</code> with one topic or an
      array. The optional call matters: <code>track</code> exists only while a page’s loaders run, not in actions or API
      handlers. Topics from layout and page loaders are combined for the whole route.
    </p>
    <Code lang="ts" title="src/notes/handler.ts" code={`import type { ActionContext, Request, Response } from 'ajo-kit'
import { minLength, object, parse, pipe, string, trim } from 'ajo-kit/validate'
import { db } from '../database'

const Note = object({ title: pipe(string(), trim(), minLength(1)), body: string() })

export async function page(req: Request) {
  req.track?.('notes')
  const notes = await db()
    .selectFrom('notes')
    .select(['id', 'title', 'created'])
    .orderBy('id', 'desc')
    .limit(50)
    .execute()

  return { notes }
}

export const actions = {
  async add(req: Request, _res: Response, action: ActionContext) {
    const input = parse(Note, req.body)
    await db().insertInto('notes').values(input).execute()
    action.emit('notes')
    return { ok: true }
  },
}`} />
    <p>There are two ways to emit, and both take one topic or an array:</p>
    <Table
      head={['Call', 'Where', 'Effect']}
      rows={[
        [<code>action.emit(topic)</code>, <>Route <a href="/docs/kit/actions">actions</a>, through their third argument</>, 'Broadcasts to live pages and adds the topics, with their new versions, to that action’s JSON response.'],
        [<><code>emit(topic)</code> from <code>ajo-kit/server</code></>, 'API handlers, loaders and other server work', 'Broadcasts only. It never adds anything to an action response.'],
      ]}
    />
    <p>
      Emit after the write is durable. For several statements, that means after the transaction commits, as shown in{' '}
      <a href="/docs/kit/database#queries">Database</a>. Prefer a few precise topics over one broad catch-all: every
      page tracking an emitted topic runs its loaders again.
    </p>

    <H2 id="stream">The live stream</H2>
    <p>
      When the route’s loaders tracked at least one topic, the browser opens an <code>EventSource</code> on the page’s
      own URL, after the first render or the navigation that reached it. Navigating to a route that tracks nothing closes
      the stream, so pages without live data cost nothing. The server runs the route’s middleware and loaders as for any
      page load; if they no longer track a topic, it answers <code>204</code> and no stream stays open. When a dropped
      stream reconnects, the client loads the route’s data again, which costs a <code>304</code> when nothing changed.
    </p>
    <p>
      When a topic is emitted, Kit waits a few milliseconds to batch further emits, then revalidates every open stream
      that tracks one of the changed topics, a few at a time. For each stream it:
    </p>
    <ol>
      <li>
        runs the route’s middleware again. If the credential no longer passes, or now belongs to someone else, the
        stream closes with an <code>expired</code> event, and the client reloads the route’s data so the application’s
        guards can send the visitor elsewhere, such as to sign in;
      </li>
      <li>runs the loaders again, and closes the stream if they no longer track any topic;</li>
      <li>sends nothing when the new payload hashes the same as the last one sent;</li>
      <li>otherwise sends the complete route payload.</li>
    </ol>
    <Code lang="json" title="One live message" code={`{
  "data": [
    {},
    { "notes": [{ "id": 8, "title": "Groceries", "created": "2026-09-25 14:02:11" }] }
  ],
  "head": { "title": "Notes" },
  "hash": "1k3v0qz",
  "topics": ["notes"],
  "versions": { "notes": 4 },
  "scope": "anon"
}`} />
    <p>
      A live message has the same shape as the route JSON of a <a href="/docs/kit/loaders#payloads">navigation</a>:{' '}
      <code>data</code> holds one entry per layout and then the page, and <code>head</code> the merged head. The client
      replaces the active route’s data with it, applies the head and renders again. Every 30 seconds the stream also
      carries a comment as a heartbeat.
    </p>
    <H3 id="payloads">Full payloads, not patches</H3>
    <p>
      Kit does not compute differences. A live message carries the same head and loader data a navigation would fetch,
      and components render it from <code>data</code> like any other. That keeps one path for rendering, at the cost of
      sending every loader’s data again when anything in the route changes. Keep live loaders bounded, for example
      with <code>limit()</code>.
    </p>

    <H2 id="freshness">Topic versions and early 304</H2>
    <p>
      Every emit increments a version counter per topic. Route responses carry the route’s <code>hash</code>, its
      sorted <code>topics</code> and their current <code>versions</code>. When the client requests a route it has cached,
      it sends that material back:
    </p>
    <Table
      head={['Request header', 'Contents']}
      rows={[
        [<code>X-Have</code>, 'The cached payload hash.'],
        [<code>X-Ajo-Versions</code>, <>The cached topic versions, as a JSON object such as <code>{'{"notes":4}'}</code>.</>],
        [<code>X-Ajo-Scope</code>, <>The <a href="#scope">cache scope</a> the entry was stored under.</>],
      ]}
    />
    <p>The server’s answer is marked with <code>X-Ajo-Cache</code>:</p>
    <Table
      head={['Status', 'X-Ajo-Cache', 'Meaning']}
      rows={[
        ['304', <code>fresh</code>, 'The scope matches and every presented version is current. The loaders did not run.'],
        ['304', <code>revalidated</code>, 'Versions had moved, but the loaders produced the same hash.'],
        ['200', <code>miss</code>, 'A new payload, or one the client did not have.'],
      ]}
    />
    <p>
      Middleware runs before the early <code>304</code>, so skipping loaders never skips authorization. A route that
      tracks no topics can still end in a hash-based <code>304</code>, but never in the early one. Full page loads always
      render HTML.
    </p>

    <H2 id="cache">The client route cache</H2>
    <p>
      The browser keeps recent route payloads in memory, keyed by URL, so going back to a page costs a <code>304</code>{' '}
      instead of a download. It holds at most 50 entries, each for up to 5 minutes. When it is full, the least recently
      used entry goes first, and the active page is never evicted by that pruning.
    </p>
    <p>
      After a successful action, the client drops cached routes that track any topic the action emitted, along with
      entries that track no topics at all. An action that emits nothing clears the whole cache, because Kit cannot know
      what it changed. The cache is not a store: components always render the active route’s data.
    </p>

    <H3 id="scope">Cache scope</H3>
    <p>
      Signing in and out are client navigations, not page reloads, so the same in-memory cache outlives a change of
      identity. Every entry is therefore partitioned by a <strong>scope</strong>, an opaque label the server derives for
      each request from the credential your authentication middleware attached: <code>req.token</code>, else{' '}
      <code>req.session</code>, else <code>req.user</code>. The identifier is hashed with its kind, so a token and a user
      that share an id never share a partition. Requests without a credential share <code>anon</code>.
    </p>
    <p>
      The scope travels in the server-rendered document, in route JSON and in live messages. The client caches a
      payload only under the scope it was computed for, and drops the previous partition when the identity changes. The
      early <code>304</code> confirms a hash only when the presented scope matches the requester’s. Without a scope,
      nothing is cached: guessing wrong would show one person another person’s data.
    </p>
    <p>
      To choose the partition yourself, set <code>req.scope</code> in a <a href="/docs/kit/api#middleware">middleware</a>.
      The label is not a secret; it only separates entries in one tab’s memory.
    </p>

    <H2 id="actions">Reconciling after actions</H2>
    <p>
      A successful action that does not redirect dispatches an <code>ajo:action</code> event with its response. If the
      emitted topics intersect the active route’s topics, the client makes sure the page catches up. When the live
      stream is open, it waits briefly for the update to arrive over SSE; if none does, or the stream is not open, it
      reloads the route’s data as JSON. The page catches up either way; SSE only saves a request.
    </p>
    <p>
      This is why actions should use <code>action.emit()</code>. Topics sent with the server-level <code>emit()</code>{' '}
      reach live streams but not the action response, so the client clears its whole cache and does not reconcile the
      page.
    </p>

    <H2 id="limits">Connection limits</H2>
    <p>
      One process holds at most 128 live streams, and at most 8 for one identity: a bearer token, a session, a user, or
      for anonymous visitors their client address. Beyond that the server answers <code>503</code> or{' '}
      <code>429</code>, both with <code>Retry-After: 30</code>, instead of opening a stream. The page keeps working; it
      reconciles through JSON after its own actions.
    </p>
    <Note kind="caution" title="Behind a reverse proxy">
      <p>
        Anonymous visitors are counted by <code>ip(req)</code>, which uses the connection address unless{' '}
        <code>TRUST_PROXY</code> is set. Behind a reverse proxy without it, every anonymous visitor shares the proxy’s
        address and its 8 streams. Set <code>TRUST_PROXY</code> only when one proxy you control appends the client
        address to <code>X-Forwarded-For</code>: Kit counts the last entry, the one that proxy wrote. On the engine, live
        responses also carry <code>X-Accel-Buffering: no</code> for proxies that honor it.
      </p>
    </Note>

    <H2 id="processes">One process</H2>
    <p>
      Topic versions, open streams and pending updates live in the memory of one server process. The supported
      production topology is one engine process with one SQLite database, and a reverse proxy or process manager in front
      is fine as long as it keeps a single application process.
    </p>
    <Note kind="caution" title="Multiple processes">
      <p>
        Several processes or instances are not coherent by default: an emit in one process never reaches streams held by
        another, and each process counts versions on its own. Running more than one would need shared topic coordination
        and update fanout, which Kit does not provide.
      </p>
    </Note>

    <Cards items={[
      ['/docs/kit/actions', 'Actions', 'Write data and emit topics from route actions.'],
      ['/docs/kit/loaders', 'Loaders', 'Read server data and track what it depends on.'],
      ['/docs/kit/database', 'Database', 'Transactions, migrations and data on disk.'],
    ]} />
    <Source href={[
      'https://github.com/cristianfalcone/ajo-kit/blob/main/packages/ajo-kit/README.md#sse-topics-live-updates',
      'https://github.com/cristianfalcone/ajo-kit/blob/main/packages/ajo-kit/README.md#route-cache-and-its-scope',
    ]} />
  </>
)
