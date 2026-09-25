import { Cards, Code, H2, H3, Note, Source, Table } from '../../ui'

export default () => (
  <>
    <p>
      Loaders read; actions write. An action is a server function exported from a route’s <code>handler.ts</code> and
      called with a <code>POST</code> to the page’s own URL. In the browser, the <code>action()</code> helper sends forms
      and values to it, tracks the request, and brings the page up to date when it succeeds.
    </p>

    <H2 id="define">Define actions</H2>
    <p>
      Export an <code>actions</code> object. Each action receives the request, the response and an action context, and
      returns the result for the browser.
    </p>
    <Code lang="ts" title="src/notes/handler.ts" code={`import { Missing, type ActionContext, type Request, type Response } from 'ajo-kit'
import { maxLength, minLength, number, object, parse, pipe, string, trim } from 'ajo-kit/validate'
import { db } from '../database'

const Note = object({
  text: pipe(string(), trim(), minLength(1, 'Write a note'), maxLength(160, 'Use at most 160 characters')),
})

const Identity = object({ id: number() })

export async function page(req: Request) {
  req.track?.('notes')
  const notes = await db().selectFrom('notes').select(['id', 'text']).orderBy('id', 'desc').limit(50).execute()
  return { notes }
}

export const actions = {
  async add(req: Request, _res: Response, action: ActionContext) {
    const { text } = parse(Note, req.body)
    await db().insertInto('notes').values({ text }).execute()
    action.emit('notes')
    return { message: 'Note added' }
  },

  async remove(req: Request, _res: Response, action: ActionContext) {
    const { id } = parse(Identity, req.body)
    const removed = await db().deleteFrom('notes').where('id', '=', id).returning('id').executeTakeFirst()
    if (!removed) throw new Missing('Note not found')
    action.emit('notes')
    return { message: 'Note removed' }
  },
}`} />
    <p>
      Kit accepts a <code>POST</code> at every page URL. The action name comes from the query string:
      {' '}<code>POST /notes?/add</code> runs <code>add</code>, and a <code>POST</code> without a <code>?/name</code> runs the
      action named <code>default</code>. Kit looks for the name in the page’s own <code>handler.ts</code> first and then in
      each ancestor directory, so an action defined beside a layout, such as a sign-out action in
      {' '}<code>src/(app)/handler.ts</code>, can be called from every page below it. An unknown name fails with
      {' '}<code>400</code>.
    </p>
    <p>
      Middleware from <code>wares.ts</code> runs before the action, as it does for page loads. Kit parses a JSON body into
      {' '}<code>req.body</code> first, up to 100 KiB: a larger body fails with <code>413</code> and malformed JSON with
      {' '}<code>422</code>. Other content types are not parsed.
    </p>

    <H2 id="context">The action context</H2>
    <p>
      The third argument is an <code>ActionContext</code>. Its one method, <code>emit(topic)</code>, takes a topic or an
      array of topics. It advances those topics, so live routes that track them refresh, and records them in this action’s
      response, so the browser that made the request refreshes too. Emit after the write has committed. Loaders, API
      handlers and background work use <code>emit()</code> from <code>ajo-kit/server</code> instead, which broadcasts
      without touching any action response. <a href="/docs/kit/live">Live updates</a> covers topics in depth.
    </p>

    <H2 id="results">Results and redirects</H2>
    <p>
      Return a JSON-compatible object; the browser receives it as the action’s <code>data</code>, with
      {' '}<code>topics</code> and <code>versions</code> added when the action emitted. Returning nothing sends
      {' '}<code>{'{ "ok": true }'}</code>. Return <code>{"{ redirect: '/notes' }"}</code> to send the browser to another route;
      the rest of the object is then dropped.
    </p>
    <p>
      The second argument is the response. Use it for headers such as cookies, as ajo-kit-auth’s
      {' '}<code>cookie.write(res, token)</code> does after a sign-in. Kit writes the body.
    </p>

    <H2 id="errors">Errors and validation</H2>
    <p>
      Throw any of the errors described in <a href="/docs/kit/loaders#errors">Loaders</a>. The status and message reach the
      browser, and messages of 500 and above are masked in production.
    </p>
    <p>
      For input, <code>parse(schema, data)</code> from <code>ajo-kit/validate</code> runs a Valibot schema and returns the
      typed output, or throws <code>Invalid</code>, a <code>400</code> that carries field messages:
    </p>
    <ul>
      <li><code>fields</code> maps each field name to its messages; issues that belong to no field go under <code>_form</code>.</li>
      <li>The message is the first form-level message, else the first field message, else “Validation failed”.</li>
    </ul>
    <p>
      The module re-exports the Valibot functions a form usually needs: <code>object</code>, <code>string</code>,
      {' '}<code>number</code>, <code>boolean</code>, <code>array</code>, <code>optional</code>, <code>literal</code>,
      {' '}<code>unknown</code>, <code>pipe</code>, <code>trim</code>, <code>toLowerCase</code>, <code>transform</code>,
      {' '}<code>email</code>, <code>minLength</code>, <code>maxLength</code>, <code>forward</code> and
      {' '}<code>partialCheck</code>, with the types <code>GenericSchema</code> and <code>InferOutput</code>. A check across
      fields can report on one of them:
    </p>
    <Code lang="ts" code={`import { forward, minLength, object, partialCheck, pipe, string } from 'ajo-kit/validate'

const Password = pipe(
  object({ password: pipe(string(), minLength(12, 'Use at least 12 characters')), confirm: string() }),
  forward(
    partialCheck([['password'], ['confirm']], input => input.password === input.confirm, 'Passwords must match'),
    ['confirm'],
  ),
)`} />
    <p>For a rule a schema cannot express, throw <code>Invalid</code> yourself:</p>
    <Code lang="ts" code={`import { Invalid } from 'ajo-kit'

throw new Invalid({ title: ['Choose another title'] }, 'Choose another title')`} />

    <H2 id="client">The action() helper</H2>
    <p>
      <code>action(name?, init?)</code> from <code>ajo-kit/client</code> returns a live object for one action. Call it once,
      before the render loop of a stateful component. It re-renders that component whenever its state changes, so it
      throws outside one; inside the loop it would start over on every render. Any stateful component on the route can use
      it, not only the page.
    </p>
    <Code lang="tsx" title="src/notes/page.tsx" code={`import type { Stateful } from 'ajo'
import type { PageArgs } from 'ajo-kit'
import { action } from 'ajo-kit/client'

type Data = { notes: { id: number; text: string }[] }

const Notes: Stateful<PageArgs<Data>> = function* () {

  const add = action<{ message: string }>('add')
  const remove = action<{ message: string }>('remove')

  for (const { data } of this) {
    const invalid = !!add.error?.fields?.text

    yield (
      <>
        <form method="post" action="?/add" set:onsubmit={add.submit}>
          <label for="note">New note</label>
          <input
            id="note" name="text" maxlength={160} required disabled={add.loading}
            aria-invalid={invalid ? 'true' : undefined} aria-describedby={add.error ? 'note-error' : undefined}
          />
          <button disabled={add.loading}>{add.loading ? 'Adding…' : 'Add'}</button>
          {add.error && <p id="note-error" role="alert">{add.error.message}</p>}
        </form>
        <ul>
          {data?.notes.map(note => (
            <li key={note.id}>
              {note.text}
              <button type="button" disabled={remove.loading} set:onclick={() => remove.invoke({ id: note.id })}>
                Delete
              </button>
            </li>
          ))}
        </ul>
        {remove.error && <p role="alert">{remove.error.message}</p>}
      </>
    )
  }
}

export default Notes`} />
    <Table
      head={['Member', 'Description']}
      rows={[
        [<code>loading</code>, 'True while a request is in flight.'],
        [<code>data</code>, 'The response body of the last successful call.'],
        [<code>error</code>, <>The last failure as an <code>Issue</code>: <code>{'{ status, message, fields? }'}</code>. A network failure reports status 500.</>],
        [<code>submit(event)</code>, 'A submit handler. It prevents the browser’s submission, sends the form’s fields, and resets the form when the call ends without an error.'],
        [<code>invoke(body?)</code>, <>Sends <code>body</code> as JSON. Resolves with the data, or <code>undefined</code> after an error, an abort or a redirect.</>],
        [<code>reset()</code>, <>Aborts any request in flight and clears <code>loading</code>, <code>data</code> and <code>error</code>.</>],
      ]}
    />
    <p>
      The helper posts to <code>?/name</code> on the current URL, or to the current URL itself when no name is given, with
      the page’s cookies and JSON headers. A new call aborts the previous one from the same helper, and unmounting the
      component aborts it too. <code>init</code> is spread into the <code>fetch</code> options and its <code>signal</code>{' '}
      is combined with the helper’s own; a <code>headers</code> entry there replaces the JSON headers, so repeat them if you
      add your own.
    </p>

    <H3 id="form-body">How submit() reads a form</H3>
    <p>
      <code>submit()</code> reads the form through <code>FormData</code> and sends a JSON object of string values keyed by
      field name. A name used by more than one control, and a <code>{'<select multiple>'}</code>, becomes an array even when
      only one value is present; that includes radio groups, whose value arrives as a one-element array. File inputs are
      skipped, unchecked checkboxes are absent, and the button that submitted the form is not included.
    </p>

    <H2 id="success">After a successful action</H2>
    <p>When a call succeeds, the helper:</p>
    <ol>
      <li>
        invalidates the client route cache. Cached routes that track an emitted topic, or no topic at all, are dropped;
        when the action emitted nothing, the whole cache is cleared;
      </li>
      <li>navigates to the target if the response is a redirect, and stops there;</li>
      <li>otherwise stores the body in <code>data</code> and dispatches an <code>ajo:action</code> event on <code>window</code> whose <code>detail</code> is that body.</li>
    </ol>
    <p>
      Kit’s router listens for that event. When the emitted topics include one the active route tracks, it gives an open
      live connection a moment to deliver the update and otherwise fetches the route again. An action that changes what the current page shows
      should therefore emit a topic that the page’s loader tracks. Your own components can listen too:
    </p>
    <Code lang="tsx" title="src/status.tsx" code={`import type { Stateful } from 'ajo'

/** Announces the message returned by any successful action on the page. */
const Status: Stateful = function* () {

  let message = ''

  if (typeof document != 'undefined') addEventListener('ajo:action', event => {
    const detail = (event as CustomEvent<{ message?: string }>).detail
    if (detail.message) this.next(() => message = detail.message!)
  }, { signal: this.signal })

  while (true) yield <p role="status">{message}</p>
}

export default Status`} />

    <H2 id="progressive">Forms without JavaScript</H2>
    <p>
      Give each form <code>method="post"</code> and an <code>action</code> attribute of <code>?/name</code>, as above, so it
      describes the same request in markup. Once the client has started, <code>submit()</code> takes over and sends JSON.
      Before that, or without JavaScript, the browser submits the form itself: Kit runs the same action and answers with a
      {' '}<code>302</code>, to the returned <code>redirect</code> or back to the page’s path, and the browser loads the page
      again with fresh data. A form without an <code>action</code> attribute posts to the current URL and runs
      {' '}<code>default</code>.
    </p>
    <p>
      Two things differ on that path. Kit parses only JSON bodies, so a native submission arrives with an empty
      {' '}<code>req.body</code>. And a thrown error renders the error page with its status instead of messages beside the
      fields. An action that must work without JavaScript can read the URL-encoded fields itself:
    </p>
    <Code lang="ts" title="src/input.ts" code={`import type { Request } from 'ajo-kit'

/** The submitted fields: parsed JSON from action(), or a native URL-encoded form post. */
export async function input(req: Request): Promise<Record<string, unknown>> {
  if (!req.headers['content-type']?.includes('application/x-www-form-urlencoded')) return req.body ?? {}
  const bytes = await req.read(16 * 1024)
  return Object.fromEntries(new URLSearchParams(new TextDecoder().decode(bytes)))
}`} />
    <p>
      Then validate with <code>parse(Note, await input(req))</code>. Repeated fields keep only their last value in this
      sketch.
    </p>

    <H2 id="csrf">CSRF and sessions</H2>
    <p>
      Actions run with the visitor’s cookies, so a page on another site must not be able to trigger them. With
      {' '}<a href="/docs/packages/auth">ajo-kit-auth</a>, add its CSRF middleware after the session middleware in the root
      {' '}<code>wares.ts</code>, as the starter does:
    </p>
    <Code lang="ts" title="src/wares.ts" code={`import type { Middleware } from 'ajo-kit'
import { wares } from 'ajo-kit-auth'

export default [wares.session(), wares.csrf] satisfies Middleware[]`} />
    <p>
      It checks unsafe requests, including actions such as sign-in that run before a session exists, and skips safe
      methods, bearer-token requests and unauthenticated API requests. A request passes with a signed, session-bound token
      (the <code>XSRF-TOKEN</code> cookie echoed in an <code>X-XSRF-TOKEN</code> header) or when its <code>Origin</code> or
      {' '}<code>Referer</code> matches the request’s own origin; anything else fails with <code>403</code>. Browsers send that
      proof with forms and <code>action()</code> calls from your own pages, so they pass without extra code.
    </p>
    <Note kind="caution">
      <p>
        Route actions authenticate with the cookie session. ajo-kit-auth accepts bearer tokens only on <code>/api</code>{' '}
        routes, so clients that hold a token should call <a href="/docs/kit/api">API routes</a> instead of actions.
      </p>
    </Note>

    <Cards items={[
      ['/docs/kit/live', 'Live updates', 'Topics, SSE payloads and the route cache.'],
      ['/docs/kit/api', 'API routes and middleware', 'HTTP method handlers and wares.ts.'],
      ['/docs/packages/auth', 'Authentication', 'Sessions, CSRF, guards and tokens.'],
    ]} />

    <Source href="https://github.com/cristianfalcone/ajo-kit/blob/main/packages/ajo-kit/README.md" label="ajo-kit README" />
  </>
)
