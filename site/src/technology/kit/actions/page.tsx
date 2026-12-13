import { Cards, Code, H2, H3, Note, Source, Table } from '../../../docs/ui'

export default () => (
  <>
    <p>
      Loaders read data; <strong>actions</strong> write it. Export an <code>actions</code> object from a route’s{' '}
      <code>handler.ts</code>, wire your form to <code>action()</code> from <code>ajo-kit/client</code>, and Kit
      handles submission, loading state, validation errors, and refreshing your page automatically.
    </p>

    <H2 id="define">Write server actions right beside your loader</H2>
    <p>
      Each action receives <code>(req, res, action)</code>, validates input, writes to SQLite, emits any affected live
      topics, and returns a plain JSON result (or a redirect):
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
      Actions answer <code>POST</code> requests at the page’s own URL: <code>POST /notes?/add</code> calls{' '}
      <code>add</code>, and a bare <code>POST /notes</code> calls <code>default</code>. Kit checks the page’s{' '}
      <code>handler.ts</code> first and walks up ancestor folders (so a shared sign-out action in a layout works from
      every page beneath it). Middleware from <code>wares.ts</code> always runs first; unknown action names fail with{' '}
      <code>400</code>.
    </p>

    <H2 id="client">Call actions from the browser with action()</H2>
    <p>
      Call <code>action(name?, init?)</code> once <strong>before the render loop</strong> of any stateful component. It
      gives you live <code>loading</code>, <code>data</code>, and <code>error</code> fields plus <code>submit()</code>{' '}
      for forms and <code>invoke()</code> for buttons:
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
      head={['Member', 'What it does']}
      rows={[
        [<code>loading</code>, 'True while this action’s request is in flight.'],
        [<code>data</code>, 'Response body from the last successful call.'],
        [<code>error</code>, <>Last failure as an <code>Issue</code> (<code>{'{ status, message, fields? }'}</code>). Network errors report status 500.</>],
        [<code>submit(event)</code>, 'Handles form submit, posts JSON, and resets the form automatically on success.'],
        [<code>invoke(body?)</code>, <>Posts JSON directly; resolves with response data (or <code>undefined</code> on error, abort, or redirect).</>],
        [<code>reset()</code>, <>Aborts any in-flight request and clears <code>loading</code>, <code>data</code>, and <code>error</code>.</>],
      ]}
    />
    <p>
      Calling an action again automatically cancels its previous in-flight request, and unmounting the component
      cancels it cleanly too. Passing custom <code>init</code> options forwards them to <code>fetch</code> (note that a
      custom <code>headers</code> object replaces the default JSON headers, so include them if you override headers).
    </p>

    <H3 id="form-body">How submit() reads form fields</H3>
    <p>
      <code>submit()</code> reads fields via <code>FormData</code> into a JSON object of strings. Repeated field names
      (including radio groups and <code>{'<select multiple>'}</code>) always arrive as string arrays; file inputs and
      unchecked checkboxes are omitted.
    </p>

    <H2 id="errors">Validation with Valibot and friendly errors</H2>
    <p>
      Validate every action body with <code>parse(schema, req.body)</code> from <code>ajo-kit/validate</code>. Valid
      data comes back fully typed; invalid input throws <code>Invalid</code> (HTTP 400) with field-level messages in{' '}
      <code>error.fields</code> (form-wide messages land under <code>_form</code>).
    </p>
    <p>
      <code>ajo-kit/validate</code> re-exports the everyday Valibot helpers so you rarely need another import:{' '}
      <code>object</code>, <code>string</code>, <code>number</code>, <code>boolean</code>, <code>array</code>,{' '}
      <code>optional</code>, <code>literal</code>, <code>unknown</code>, <code>pipe</code>, <code>trim</code>,{' '}
      <code>toLowerCase</code>, <code>transform</code>, <code>email</code>, <code>minLength</code>,{' '}
      <code>maxLength</code>, <code>forward</code>, <code>partialCheck</code>, plus <code>GenericSchema</code> and{' '}
      <code>InferOutput</code>.
    </p>
    <Code lang="ts" code={`import { forward, minLength, object, partialCheck, pipe, string } from 'ajo-kit/validate'

const Password = pipe(
  object({ password: pipe(string(), minLength(12, 'Use at least 12 characters')), confirm: string() }),
  forward(
    partialCheck([['password'], ['confirm']], input => input.password === input.confirm, 'Passwords must match'),
    ['confirm'],
  ),
)`} />
    <p>You can also throw <code>Invalid</code> (or any error from <a href="/technology/kit/loaders#errors">Loaders</a>) directly for custom checks:</p>
    <Code lang="ts" code={`import { Invalid } from 'ajo-kit'

throw new Invalid({ title: ['Choose another title'] }, 'Choose another title')`} />

    <H2 id="context">Refreshing the page with action.emit()</H2>
    <p>
      After your database write commits, call <code>action.emit('notes')</code> (accepts one topic or an array). That
      both broadcasts to every other open tab tracking <code>notes</code> and tells the browser that submitted the form
      to refresh its route data right away. (Inside API routes or background jobs, use <code>emit()</code> from{' '}
      <code>ajo-kit/server</code> instead; see <a href="/technology/kit/live">Live updates</a>.)
    </p>

    <H2 id="results">Return values, cookies, and redirects</H2>
    <ul>
      <li><strong>Plain object:</strong> arrives in <code>action.data</code> on the client (returning nothing sends <code>{'{ "ok": true }'}</code>).</li>
      <li><strong>Redirect:</strong> return <code>{"{ redirect: '/notes' }"}</code> to send the browser to another route.</li>
      <li><strong>Headers / cookies:</strong> set them on the second argument <code>res</code> (for example, <code>cookie.write(res, token)</code> on sign-in); Kit writes the response body.</li>
    </ul>

    <H3 id="body">Body parsing and the 100 KiB limit</H3>
    <p>
      Actions parse JSON bodies (when <code>Content-Type</code> is JSON or absent) and native HTML form bodies
      (<code>application/x-www-form-urlencoded</code>) into <code>req.body</code>. The body size limit is 100 KiB:
      larger payloads fail with <code>413</code> “Content Too Large”, malformed JSON fails with <code>422</code>{' '}
      “Invalid content”, and page <code>GET</code> requests never parse a body. Other content types stay unparsed for
      API handlers to read with <code>req.read(limit)</code>.
    </p>

    <H2 id="success">What happens after success (and toast notifications)</H2>
    <p>
      When an action succeeds, Kit invalidates matching entries in the client route cache (or the whole cache if no
      topic was emitted), follows any <code>redirect</code>, refreshes the active page if its topics were emitted, and
      fires a <code>window</code> event named <code>ajo:action</code> with the response body. You can listen to it to
      build a global toast or status banner in ten lines:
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

    <H2 id="progressive">Works even before JavaScript loads</H2>
    <p>
      Write <code>{'<form method="post" action="?/add" set:onsubmit={add.submit}>'}</code>. Once hydrated,{' '}
      <code>submit()</code> sends JSON smoothly without reloading. If JavaScript has not loaded yet, the browser posts
      the form natively, Kit runs the exact same action, and answers with a <code>302</code> redirect back to the page
      (just remember native form fields arrive as strings, and thrown errors render the error page instead of inline
      field messages).
    </p>

    <H2 id="csrf">CSRF protection and tokens</H2>
    <p>
      Because actions rely on cookie sessions, register <code>wares.csrf</code> right after <code>wares.session()</code>{' '}
      in your root <code>wares.ts</code> when using <a href="/technology/kit/packages/auth">ajo-kit-auth</a>. Your own forms and{' '}
      <code>action()</code> calls pass automatically with zero hidden tokens (see{' '}
      <a href="/technology/kit/packages/auth#csrf">CSRF protection</a>).
    </p>
    <Note kind="caution" title="Bearer tokens belong on /api routes">
      <p>
        Route actions always authenticate via cookie sessions. Scripts or mobile apps using bearer tokens should call{' '}
        <a href="/technology/kit/api">API routes</a> under <code>/api</code> instead.
      </p>
    </Note>

    <Cards items={[
      ['/technology/kit/live', 'Live updates', 'How topics keep open browser tabs in sync automatically.'],
      ['/technology/kit/api', 'API routes and middleware', 'Serve JSON endpoints under /api and share wares.ts.'],
      ['/technology/kit/packages/auth', 'Authentication', 'Cookie sessions, CSRF protection, route guards, and tokens.'],
    ]} />

    <Source href="https://github.com/cristianfalcone/ajo/blob/main/packages/ajo-kit/README.md" />
  </>
)
