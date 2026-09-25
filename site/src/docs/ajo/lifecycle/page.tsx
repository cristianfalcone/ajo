import { Cards, Code, H2, H3, Note, Source, Table } from '../../ui'

export default () => (
  <>
    <p>
      A stateful component’s lifecycle follows the order of its code. Setup runs before the loop, each render is one
      pass through the loop, and cleanup lives in a <code>finally</code> block or behind <code>this.signal</code>. There are
      no lifecycle methods to register. This page covers how a component ends, how to clean up after it, how to load
      data and how errors travel up the tree.
    </p>

    <H2 id="phases">From first render to the end</H2>
    <Table
      head={['Moment', 'What runs']}
      rows={[
        ['First render', 'The code before the loop, then the loop up to the first yield.'],
        ['Every later render', 'The generator resumes after its last yield and runs to the next one.'],
        ['End', <>The <code>finally</code> blocks run, then <code>this.signal</code> aborts. If the host was removed, refs then receive <code>null</code>.</>],
      ]}
    />
    <p>A component ends when one of these happens:</p>
    <ul>
      <li>A render removes it from the tree, directly or together with an ancestor.</li>
      <li>Other code removes its host from the document, as described in <a href="#removal">Removal outside Ajo</a>.</li>
      <li>Something calls <code>return()</code> on it.</li>
      <li>Its generator finishes.</li>
    </ul>
    <p>Nested components end from the inside out: the deepest descendants first, the component itself last.</p>

    <H2 id="signal">this.signal</H2>
    <p>
      Every stateful component has <code>this.signal</code>, an <code>AbortSignal</code> that aborts when the component ends.
      Pass it to any API that accepts a signal, and that API cleans up after itself.
    </p>
    <Code lang="tsx" title="src/quick-note.tsx" code={`import type { Stateful } from 'ajo'

export const QuickNote: Stateful = function* () {

  let open = false

  document.addEventListener('keydown', e => {
    if (e.altKey && e.code == 'KeyN') this.next(() => open = !open)
  }, { signal: this.signal }) // removed when the component ends

  while (true) yield open
    ? <textarea placeholder="A quick note" />
    : <p>Press Alt+N to write a quick note.</p>
}`} />
    <p>For an API without a signal option, register an <code>abort</code> listener that undoes the setup:</p>
    <Code lang="tsx" code={`const id = setInterval(() => this.next(), 60_000)
this.signal.addEventListener('abort', () => clearInterval(id))

const observer = new ResizeObserver(() => this.next())
observer.observe(this)
this.signal.addEventListener('abort', () => observer.disconnect())`} />
    <p>
      Each run of the generator gets its own signal. After a <a href="#return">reset</a>, the setup code runs again with a
      fresh one, so listeners registered this way are removed and added back without extra code.
    </p>

    <H2 id="finally">Cleanup with try and finally</H2>
    <p>
      A generator’s <code>finally</code> block runs when the generator ends, which makes it the other natural place for
      cleanup. Wrap the loop in <code>try</code>:
    </p>
    <Code lang="tsx" title="src/clock.tsx" code={`import type { Stateful } from 'ajo'

export const Clock: Stateful = function* () {

  let now = new Date()

  const id = setInterval(() => this.next(() => now = new Date()), 1000)

  try {
    while (true) yield <time>{now.toLocaleTimeString()}</time>
  } finally {
    clearInterval(id)
  }
}`} />
    <p>
      The <code>finally</code> block runs before the signal aborts, so inside it <code>this.signal.aborted</code> is
      still <code>false</code>.
    </p>

    <H2 id="async">Async work</H2>
    <p>
      Start async work in the setup code, pass it the signal, and apply the result with <code>this.next()</code>. The loop
      renders whichever state the component is in.
    </p>
    <Code lang="tsx" title="src/note-view.tsx" code={`import type { Stateful } from 'ajo'

type Note = { id: string; title: string; body: string }

export const NoteView: Stateful<{ id: string }> = function* ({ id }) {

  let note = null as Note | null
  let error = null as Error | null

  fetch(\`/api/notes/\${id}\`, { signal: this.signal })
    .then(res => res.ok ? res.json() : Promise.reject(new Error(\`HTTP \${res.status}\`)))
    .then((data: Note) => this.next(() => note = data))
    .catch(e => e.name == 'AbortError' || this.next(() => error = e))

  while (true) {
    if (error) yield <p role="alert">Could not load the note: {error.message}</p>
    else if (!note) yield <p>Loading…</p>
    else yield <article><h1>{note.title}</h1><p>{note.body}</p></article>
  }
}`} />
    <p>
      If the component ends while the request is in flight, the signal aborts it and the promise rejects with
      an <code>AbortError</code>. That is expected rather than a failure, and there is nothing left to show, so
      the <code>catch</code> filters it out. Any other error is rendered.
    </p>
    <p>
      This component loads once, for the <code>id</code> of its first render. If the id can change while it stays mounted,
      render it with <code>key={'{id}'}</code>, so a new id means a new component, or move the loading into a keyed
      loader that runs inside the loop, as in <a href="/docs/ajo/cloves#loader">Cloves</a>.
    </p>
    <Note kind="tip">
      <p>
        <code>this.next()</code> also accepts an async callback and returns its promise. Only the part of the callback
        before its first <code>await</code> is included in the render that <code>next()</code> performs.
      </p>
    </Note>

    <H2 id="errors">Error boundaries</H2>
    <p>
      An error thrown during a render, by a stateless component or by a descendant’s generator, travels up to the
      nearest stateful component and is thrown into its generator at the <code>yield</code> where it is paused. An error thrown
      by a <code>this.next()</code> callback starts at the component that called it. Put <code>try</code> and <code>catch</code> inside
      the loop, and the component becomes a boundary:
    </p>
    <Code lang="tsx" title="src/boundary.tsx" code={`import type { Stateful, WithChildren } from 'ajo'

export const Boundary: Stateful<WithChildren> = function* () {

  for (const { children } of this) {
    try {
      yield children
    } catch (error) {
      yield (
        <div role="alert">
          <p>{error instanceof Error ? error.message : String(error)}</p>
          <button set:onclick={() => this.next()}>Try again</button>
        </div>
      )
    }
  }
}`} />
    <p>
      The <code>catch</code> block yields a fallback in place of the children. The next render continues the loop, and
      the <code>try</code> block renders the children again, so the retry button needs nothing more
      than <code>this.next()</code>.
    </p>
    <p>
      When an error passes through a stateful component that does not catch it, Ajo hands it to the next ancestor as a
      new <code>Error</code> with the same message, and the error it replaces as its <code>cause</code>.
      Check <code>error.cause</code> if you look for a specific error class. When no component catches the error, it is thrown
      from the call that started the render: <code>render()</code>, <code>this.next()</code> or the event handler that called
      it. An error thrown by a <code>finally</code> block while its component is removed also goes to the nearest
      boundary above it; the component still ends and its signal still aborts.
    </p>
    <H3 id="throw">Routing errors with this.throw()</H3>
    <p>
      Errors in async code happen outside any render, where no boundary can see them. Route one explicitly
      with <code>this.throw(error)</code>: Ajo throws it into the component itself first, then into its ancestors, until one
      catches it.
    </p>
    <Code lang="tsx" code={`const upload = async () => {
  try {
    await sync(notes)
    this.next(() => synced = true)
  } catch (error) {
    this.throw(error) // the nearest boundary renders its fallback
  }
}`} />

    <H2 id="return">Ending and resetting</H2>
    <p>
      <code>this.return()</code> ends the component’s generator: its <code>finally</code> blocks run and its signal aborts. By
      default it ends every stateful component inside it as well; <code>this.return(false)</code> ends only this one. The
      host element and its DOM stay where they are.
    </p>
    <p>
      A component that has ended starts over on its next render, whether that comes from <code>this.next()</code> or from its
      parent: from the top of the generator, with fresh state and a fresh signal. A reset is therefore two calls.
    </p>
    <Code lang="tsx" title="src/compose.tsx" code={`import type { Stateful } from 'ajo'

export const Compose: Stateful = function* () {

  let title = ''

  // End this run, including every component inside, then start again from the top.
  const discard = () => { this.return(); this.next() }

  while (true) yield (
    <form set:onsubmit={(e: SubmitEvent) => e.preventDefault()}>
      <input set:value={title} set:oninput={e => title = (e.target as HTMLInputElement).value} />
      <button type="button" set:onclick={discard}>Discard</button>
    </form>
  )
}`} />
    <p>
      The same works from outside through a ref: <code>el.return()</code> followed by <code>el.next()</code>. When a generator
      finishes on its own, the value it returns is rendered, the component ends as if <code>return()</code> had been called,
      and its next render starts it again.
    </p>

    <H2 id="next-rules">The rules of this.next()</H2>
    <ul>
      <li>It returns what the callback returned, or <code>undefined</code> without a callback.</li>
      <li>
        It does nothing while the host is not connected to the document, or while the component is ending. The callback
        is not called either, so callbacks that arrive late are harmless.
      </li>
      <li>
        It is not re-entrant. Called while the same component, or one of its ancestors, is rendering, it runs the
        callback but does not start a nested render.
      </li>
      <li>
        In setup code, before the first <code>yield</code>, assign state directly. On a fresh mount the host is not in the
        document yet, so <code>next()</code> would skip its callback.
      </li>
      <li>An abort listener that calls it while its component is being removed does not restart the component.</li>
      <li>If the callback throws, the error is routed as with <code>this.throw()</code>.</li>
    </ul>

    <H2 id="removal">Removal outside Ajo</H2>
    <p>
      Other code can remove a host too, with <code>element.remove()</code>, a library that replaces some content,
      or <code>innerHTML</code> on a parent. Ajo notices. Once the first stateful component mounts, Ajo observes the document
      with a <code>MutationObserver</code>. When a removed element is no longer connected, Ajo ends the components inside
      it, forgets their keys and calls their refs with <code>null</code>.
    </p>
    <p>
      This cleanup is asynchronous: it runs in a microtask after the removal, not during it. A node that was moved rather
      than removed is connected again by then, and is left alone.
    </p>

    <Cards items={[
      ['/docs/ajo/cloves', 'Cloves', 'Package setup, cleanup and invalidation as reusable functions.'],
      ['/docs/ajo/context', 'Context', 'Share values with every component below a provider.'],
      ['/docs/ajo/server-rendering', 'Server rendering', 'What a stateful component does during SSR.'],
    ]} />

    <Source href="https://github.com/cristianfalcone/ajo/blob/main/README.md" label="README.md in cristianfalcone/ajo" />
  </>
)
