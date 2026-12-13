import { Cards, Code, H2, H3, Note, Source, Table } from '../../../docs/ui'
import Topics from './topics'

export default () => (
  <>
    <p>
      Real-time UI usually means adding WebSockets, a pub/sub broker, and a client state store. In Ajo Kit, it takes
      two lines: your loader names what it reads with <code>req.track?.()</code>, and your write announces what changed
      with <code>action.emit()</code>. Every open browser tab watching that topic refreshes automatically over
      server-sent events (SSE).
    </p>

    <H2 id="topics">Two lines to make any page live</H2>
    <p>
      A <strong>topic</strong> is just any string you pick, such as <code>'notes'</code>, <code>'note:42'</code>, or{' '}
      <code>{'`notes:${userId}`'}</code>. Call <code>req.track?.()</code> inside a loader (use optional chaining{' '}
      <code>?.</code> because <code>track</code> only exists during route loaders), then call <code>action.emit()</code>{' '}
      after your write commits:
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
    <p>Use the right emit function depending on where the write happened (both accept one string or an array):</p>
    <Table
      head={['Function', 'Use it in', 'What it does']}
      rows={[
        [<code>action.emit(topic)</code>, <>Route <a href="/technology/kit/actions">actions</a> (3rd argument)</>, 'Broadcasts to all open live streams AND embeds the updated topic versions in the action response so the caller’s own tab reconciles smoothly.'],
        [<><code>emit(topic)</code> from <code>ajo-kit/server</code></>, 'API routes, webhooks, and background tasks', 'Broadcasts to all open live streams without touching any action response.'],
      ]}
    />
    <p>
      Always emit <em>after</em> your write or transaction commits (see <a href="/technology/kit/database#queries">Database</a>).
      Prefer narrow topics (like <code>note:42</code> or <code>notes:7</code>) over one global topic so only affected
      pages re-run their loaders.
    </p>

    <H3 id="listeners">Which tabs refresh?</H3>
    <p>
      You saved note 42. Choose which topics to emit in this simulation. A tab tracking <code>notes</code>{' '}
      only hears that exact name. Send both topics to update the list and the detail view together.
    </p>
    <Topics />

    <H2 id="stream">How the live stream works</H2>
    <p>
      Whenever a route’s loaders track at least one topic, the browser automatically opens an <code>EventSource</code>{' '}
      on that page’s URL (navigating away to a non-live page closes it immediately, so static pages cost zero open
      connections).
    </p>
    <p>When a tracked topic is emitted, Kit batches rapid emits for a few milliseconds, then for each watching tab:</p>
    <ol>
      <li><strong>Re-checks middleware:</strong> if a user’s session expired or changed, the stream closes with an <code>expired</code> event and the tab reloads so your auth guards can redirect them.</li>
      <li><strong>Re-runs loaders:</strong> computes the fresh route payload (closing the stream if the route no longer tracks any topics).</li>
      <li><strong>Skips unchanged data:</strong> hashes the payload and sends nothing if the result is identical to the last update.</li>
      <li><strong>Pushes the update:</strong> sends the fresh payload, which Ajo reconciles right into the live DOM without flickering (plus a quiet comment heartbeat every 30 seconds).</li>
    </ol>
    <Code lang="json" title="What one live event carries" code={`{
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

    <H3 id="payloads">Full route payloads, one rendering path</H3>
    <p>
      Live messages have the exact same JSON shape as a <a href="/technology/kit/loaders#payloads">client navigation</a>, so
      your components render from <code>data</code> with zero diff/patch code. Because every loader on the route sends
      its full result on change, keep live queries bounded with <code>limit()</code>.
    </p>

    <H2 id="freshness">Bonus: zero-query 304s on revisits</H2>
    <p>
      Every emit bumps an in-memory version counter for that topic. When a user navigates back to a recently visited
      page, the browser sends its cached hash (<code>X-Have</code>), topic versions (<code>X-Ajo-Versions</code>), and
      cache <a href="#scope">scope</a> (<code>X-Ajo-Scope</code>). After middleware passes, Kit checks the versions and
      answers with <code>X-Ajo-Cache</code>:
    </p>
    <Table
      head={['Status', 'X-Ajo-Cache', 'What happened']}
      rows={[
        ['304', <code>fresh</code>, 'Scope matches and every topic version is unchanged. Loaders were skipped completely.'],
        ['304', <code>revalidated</code>, 'A topic bumped, loaders ran, and the final payload hash was still identical.'],
        ['200', <code>miss</code>, 'Fresh payload returned to the browser.'],
      ]}
    />

    <H2 id="cache">The client route cache and identity safety</H2>
    <p>
      The browser keeps up to 50 recent routes in memory for up to 5 minutes (LRU eviction, never dropping the active
      page). After an action succeeds, Kit evicts cached entries tracking any emitted topic (or clears the entire cache
      if the action emitted nothing).
    </p>

    <H3 id="scope">Cache scope (why sign-out never leaks data)</H3>
    <p>
      Because signing in and out happen via client navigation without reloading the tab, Kit partitions the browser
      cache by an opaque <strong>scope</strong> derived on the server from <code>req.token</code>,{' '}
      <code>req.session</code>, or <code>req.user</code> (anonymous visitors share <code>anon</code>). Whenever your
      identity changes, the old partition is dropped immediately, and if no scope is present, nothing is cached at all.
      You can override the partition by setting <code>req.scope</code> in{' '}
      <a href="/technology/kit/api#middleware">middleware</a>.
    </p>

    <H2 id="actions">How actions and live streams coordinate</H2>
    <p>
      When an action succeeds using <code>action.emit()</code> and the active page tracks that topic, the browser gives
      the open SSE stream a brief moment to deliver the update, and falls back to fetching the route JSON if the stream
      is closed. Using server-level <code>emit()</code> inside an action skips the action response metadata, so stick
      to <code>action.emit()</code> inside actions.
    </p>

    <H2 id="limits">Connection budgets and reverse proxies</H2>
    <p>
      One process allows up to <strong>128 live streams total</strong> and <strong>8 per identity</strong> (token,
      session, user, or client IP for anonymous users). Above those limits the server responds <code>503</code> or{' '}
      <code>429</code> with <code>Retry-After: 30</code>; the page keeps working normally and updates via JSON after
      its own actions.
    </p>
    <Note kind="caution" title="Running behind nginx or a reverse proxy">
      <p>
        Without <code>TRUST_PROXY=1</code>, every anonymous visitor shares the proxy’s IP and its 8-stream limit. Set{' '}
        <code>TRUST_PROXY=1</code> only when a proxy you control appends the real client IP to{' '}
        <code>X-Forwarded-For</code>. On Ajo Engine, live streams automatically send <code>X-Accel-Buffering: no</code>{' '}
        so proxies stream events immediately.
      </p>
    </Note>

    <H2 id="processes">Single-process by design</H2>
    <p>
      Topic counters and open SSE streams live in process memory, matching Kit’s production topology of one Ajo Engine
      process with one local SQLite database.
    </p>
    <Note kind="caution" title="Multi-instance caveat">
      <p>
        If you run multiple separate processes behind a load balancer, an emit in process A will not reach SSE streams
        connected to process B. Kit does not include cross-process pub/sub fanout.
      </p>
    </Note>

    <Cards items={[
      ['/technology/kit/actions', 'Actions', 'Trigger live refreshes cleanly with action.emit().'],
      ['/technology/kit/loaders', 'Loaders', 'Track topics alongside server queries.'],
      ['/technology/kit/database', 'Database', 'Transactions, migrations, and SQLite on disk.'],
    ]} />
    <Source href={[
      'https://github.com/cristianfalcone/ajo/blob/main/packages/ajo-kit/README.md#sse-topics-live-updates',
      'https://github.com/cristianfalcone/ajo/blob/main/packages/ajo-kit/README.md#route-cache-and-its-scope',
    ]} />
  </>
)
