import { Cards, Code, H2, H3, Note, Source, Table } from '../../../docs/ui'

export default () => (
  <>
    <p>
      In Ajo, there are no lifecycle hooks to memorize. Your component’s lifecycle is simply the order your generator
      runs: setup happens before the loop, updates happen inside the loop, and cleanup runs automatically via{' '}
      <code>this.signal</code> or a standard <code>try / finally</code> block.
    </p>

    <H2 id="phases">The whole lifecycle in three rows</H2>
    <Table
      head={['Moment', 'What runs']}
      rows={[
        ['Mount (first render)', 'Everything before the loop, then the loop up to the first yield.'],
        ['Update', 'The generator resumes right after its last yield and runs to the next one.'],
        ['Unmount (end)', <>Your <code>finally</code> blocks run, then <code>this.signal</code> aborts, and removed refs receive <code>null</code>.</>],
      ]}
    />
    <p>
      A component ends whenever a parent stops rendering it, external DOM code removes its host, something calls{' '}
      <code>return()</code>, or the generator exits naturally. Nested components always tear down from the deepest
      child upward.
    </p>

    <H2 id="signal">Effortless cleanup with this.signal</H2>
    <p>
      Every stateful component owns <code>this.signal</code>, a standard browser <code>AbortSignal</code> that fires
      the moment the component ends. Pass it straight to <code>addEventListener</code> or <code>fetch</code> and
      cleanup happens automatically:
    </p>
    <Code lang="tsx" title="src/quick-note.tsx" code={`import type { Stateful } from 'ajo'

export const QuickNote: Stateful = function* () {

  let open = false

  document.addEventListener('keydown', e => {
    if (e.altKey && e.code == 'KeyN') this.next(() => open = !open)
  }, { signal: this.signal }) // automatically removed on unmount or reset

  while (true) yield open
    ? <textarea placeholder="A quick note" />
    : <p>Press Alt+N to write a quick note.</p>
}`} />
    <p>For timers, observers, or WebSockets that do not accept a signal directly, hook into its <code>abort</code> event:</p>
    <Code lang="tsx" code={`const id = setInterval(() => this.next(), 60_000)
this.signal.addEventListener('abort', () => clearInterval(id))

const observer = new ResizeObserver(() => this.next())
observer.observe(this)
this.signal.addEventListener('abort', () => observer.disconnect())`} />
    <p>
      Every fresh run of a component gets a brand-new signal, so resetting a component automatically tears down old
      listeners and sets up fresh ones.
    </p>

    <H2 id="finally">Cleanup with try and finally</H2>
    <p>
      Prefer keeping setup and teardown visibly paired? Wrap your render loop in <code>try / finally</code>. When the
      component unmounts, JavaScript runs the <code>finally</code> block right before <code>this.signal</code> aborts
      (so <code>this.signal.aborted</code> is still <code>false</code> inside <code>finally</code>):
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

    <H2 id="async">Fetching data and async work</H2>
    <p>
      Kick off a <code>fetch</code> in setup with <code>{'{ signal: this.signal }'}</code>, update local state inside{' '}
      <code>this.next()</code> when it resolves, and let the loop render loading, error, or data:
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
      If the user navigates away mid-request, <code>this.signal</code> cancels the fetch and the <code>catch</code>{' '}
      quietly ignores the expected <code>AbortError</code>.
    </p>
    <p>
      Need to reload whenever <code>id</code> changes? Either pass <code>key={'{id}'}</code> on the component so Ajo
      mounts a fresh instance for each ID, or use a keyed loader clove inside the loop (see{' '}
      <a href="/technology/ajo/cloves#loader">Cloves</a>).
    </p>
    <Note kind="tip" title="Async callbacks in this.next()">
      <p>
        You can pass an <code>async</code> function to <code>this.next()</code> and await its returned promise. Only
        changes made before the first <code>await</code> appear in that immediate render; call <code>this.next()</code>{' '}
        again after the <code>await</code> to reflect the final result.
      </p>
    </Note>

    <H2 id="errors">Error boundaries with plain try / catch</H2>
    <p>
      If a child component throws during render (or a <code>this.next()</code> callback throws), Ajo throws that exact
      error into the nearest stateful parent right at its paused <code>yield</code>. Wrap <code>yield children</code>{' '}
      in a plain <code>try / catch</code> to build an error boundary:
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
      Clicking “Try again” simply calls <code>this.next()</code>, which advances the loop back into the{' '}
      <code>try</code> block and re-renders the children. Uncaught errors bubble up to the next ancestor (or out of{' '}
      <code>render()</code> / <code>this.next()</code> if no boundary catches them). Errors thrown in a{' '}
      <code>finally</code> block during removal also bubble up without blocking teardown.
    </p>

    <H3 id="throw">Sending async errors to a boundary with this.throw()</H3>
    <p>
      Errors inside timers or promises happen outside any render. Forward them to the nearest boundary explicitly with{' '}
      <code>this.throw(error)</code>:
    </p>
    <Code lang="tsx" code={`const upload = async () => {
  try {
    await sync(notes)
    this.next(() => synced = true)
  } catch (error) {
    this.throw(error) // nearest Boundary renders its fallback
  }
}`} />

    <H2 id="return">Resetting a component from scratch</H2>
    <p>
      <code>this.return()</code> ends the generator cleanly (running <code>finally</code> blocks and aborting{' '}
      <code>this.signal</code> for this component and its children; pass <code>this.return(false)</code> to end only
      this one). Its next render then starts over from line 1 with brand-new state.
    </p>
    <Code lang="tsx" title="src/compose.tsx" code={`import type { Stateful } from 'ajo'

export const Compose: Stateful = function* () {

  let title = ''

  // Tear down this run and restart from the top in two lines.
  const discard = () => { this.return(); this.next() }

  while (true) yield (
    <form set:onsubmit={(e: SubmitEvent) => e.preventDefault()}>
      <input set:value={title} set:oninput={e => title = (e.target as HTMLInputElement).value} />
      <button type="button" set:onclick={discard}>Discard</button>
    </form>
  )
}`} />
    <p>
      You can do the exact same reset from outside via a ref (<code>el.return(); el.next()</code>). If a generator
      returns on its own, Ajo renders its return value, ends the component, and starts fresh on the next render.
    </p>

    <H2 id="next-rules">Quick reference: the rules of this.next()</H2>
    <ul>
      <li><strong>Return value:</strong> returns whatever your callback returned (or <code>undefined</code> if called with no callback).</li>
      <li><strong>Safe after unmount:</strong> if the host is disconnected or ending, <code>this.next()</code> is a no-op and skips the callback, so late async replies never crash.</li>
      <li><strong>Not re-entrant:</strong> if called while this component or an ancestor is already rendering, it runs the callback without starting a nested render.</li>
      <li><strong>Before the first yield:</strong> assign setup variables directly instead of calling <code>this.next()</code>, because a brand-new host is not attached to the document yet.</li>
      <li><strong>During abort:</strong> calling <code>this.next()</code> from an abort listener will never accidentally restart a removed component.</li>
      <li><strong>Thrown errors:</strong> exceptions inside the callback route through <code>this.throw()</code> to the nearest error boundary.</li>
    </ul>

    <H2 id="removal">What if external code removes the element?</H2>
    <p>
      Even if a third-party script calls <code>element.remove()</code> or wipes a parent with <code>innerHTML</code>,
      Ajo still cleans up. Once the first stateful component mounts, a lightweight <code>MutationObserver</code> watches
      for disconnected hosts and ends their components in a microtask (leaving nodes that were merely moved alone).
    </p>

    <Cards items={[
      ['/technology/ajo/cloves', 'Cloves', 'Package setup, cleanup, and updates as reusable plain functions.'],
      ['/technology/ajo/context', 'Context', 'Share values down a component tree without prop drilling.'],
      ['/technology/ajo/server-rendering', 'Server rendering', 'How lifecycle and signals behave during SSR.'],
    ]} />

    <Source href="https://github.com/cristianfalcone/ajo/blob/main/packages/ajo/README.md" />
  </>
)
