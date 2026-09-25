import { Cards, Code, H2, Note, Source } from '../../ui'

export default () => (
  <>
    <p>
      Other frameworks need a dedicated mechanism to share component logic. React has hooks, with ordering rules
      because state lives in positional slots; Vue has composables, wired into a reactivity graph. Ajo needs neither. A
      generator body runs once, so its closures are real, and the component already exposes everything shared logic
      needs: <code>this.signal</code> for cleanup and <code>this.next()</code> for invalidation.
    </p>
    <p>
      A <strong>clove</strong> is that idea as a convention. Ajo means garlic, and a bulb is made of cloves: a
      clove is a plain function that takes the component’s host and returns a live view of one concern. There is no
      runtime behind it, no registry and no ordering rule.
    </p>

    <H2 id="first">A first clove</H2>
    <Code lang="tsx" title="src/cloves/pointer.ts" code={`import type { Host } from 'ajo'

/** Tracks the pointer position while the component is mounted. */
export const pointer = (host: Host) => {

  const pos = { x: 0, y: 0 }

  if (typeof document != 'undefined' && host.nodeType == 1) // inert during server rendering
    document.addEventListener('pointermove',
      e => host.next(() => { pos.x = e.clientX; pos.y = e.clientY }),
      { signal: host.signal }) // removed on unmount and on reset

  return pos
}`} />
    <Code lang="tsx" code={`const Cursor: Stateful = function* () {
  const pos = pointer(this) // setup: call it before the loop
  while (true) yield <p>{pos.x}, {pos.y}</p>
}`} />
    <p>
      The component calls the clove once, in its setup code, and keeps the object it returns. The clove mutates that
      object and asks the host to render again; the component reads it in the loop like any other state.
    </p>

    <H2 id="rules">The six rules</H2>
    <p>These rules are what make a clove reliable. All six apply to every clove.</p>
    <ol>
      <li>
        <strong>The signature is <code>{'(host, options?) => view'}</code>.</strong> The host, <code>this</code>, always comes
        first. Options go in a single object with defaults, never in positional flags.
      </li>
      <li>
        <strong>Cleanup goes through <code>host.signal</code>, and only through it.</strong> Pass <code>{'{ signal: host.signal }'}</code> to <code>addEventListener</code>; for
        timers, observers and sockets, register an <code>abort</code> listener. Never return a dispose function. Teardown then
        composes with unmount and with a reset: <code>el.return()</code> followed by <code>el.next()</code> restarts the generator
        with a fresh signal, setup runs again and the clove subscribes again with no extra code.
      </li>
      <li>
        <strong>Invalidation goes through <code>host.next(fn)</code></strong>, with the state mutated
        inside <code>fn</code>. That is safe by design: it does nothing after unmount and never renders re-entrantly.
      </li>
      <li>
        <strong>The view is a stable reference.</strong> Mutate its fields; never reassign or spread it, which breaks the
        live connection, the same contract Ajo’s own args object follows. Use getters for derived values. Name state as
        nouns, such as <code>x</code>, <code>open</code> or <code>data</code>, and methods as verbs, such as <code>load</code> or <code>start</code>.
      </li>
      <li>
        <strong>Per-render input is an explicit call inside the render loop</strong>, which does nothing when the input
        has not changed. There is no hidden dependency tracking; in Ajo, lifecycle is code position.
      </li>
      <li>
        <strong>Cloves are inert on the server, by shape.</strong> During server rendering the host only implements the
        protocol: there is no DOM, and <code>next</code> does nothing. Guard DOM access
        with <code>{"typeof document != 'undefined' && host.nodeType == 1"}</code> and always return a view of the right shape, so
        universal components can call cloves unconditionally.
      </li>
    </ol>
    <p>
      Name cloves after what they provide, as <code>pointer</code> or <code>loader</code>. A <code>use</code> prefix would
      suggest React’s rules, and none of them apply here.
    </p>

    <H2 id="host-type">The Host type</H2>
    <p>
      TypeScript users write cloves against <code>Host</code> from <code>ajo</code>: the host protocol together with its DOM
      element. Any stateful component’s <code>this</code> satisfies it. Pass an element type to narrow it when a clove needs
      a particular element.
    </p>
    <Code lang="ts" code={`import type { Host } from 'ajo'

const focus = (host: Host) => { /* host.signal, host.next(), host.addEventListener()… */ }
const input = (host: Host<HTMLInputElement>) => host.value`} />

    <H2 id="loader">Per-render input: a keyed loader</H2>
    <p>
      A clove that depends on args exposes a method, and the component calls it on every render, inside the loop. The
      method remembers its last input and does nothing when it has not changed.
    </p>
    <Code lang="tsx" title="src/cloves/loader.ts" code={`import type { Host } from 'ajo'

/** Loads JSON for a URL, again only when the URL changes. */
export const loader = <T,>(host: Host) => {

  let key: string | undefined

  const q = {
    data: null as T | null,
    error: null as Error | null,
    loading: false,
    load(url: string) {
      if (url == key) return // unchanged input: nothing to do
      key = url
      q.loading = true
      q.data = q.error = null
      if (typeof document == 'undefined' || host.nodeType != 1) return // server: stay in the loading shape
      fetch(url, { signal: host.signal })
        .then(res => res.json())
        .then(data => url == key && host.next(() => { q.data = data; q.loading = false }))
        .catch(e => e.name == 'AbortError' || url != key || host.next(() => { q.error = e; q.loading = false }))
    },
  }

  return q
}`} />
    <Code lang="tsx" title="src/note-page.tsx" code={`import type { Stateful } from 'ajo'
import { loader } from './cloves/loader'

type Note = { title: string; body: string }

export const NotePage: Stateful<{ id: string }> = function* () {

  const note = loader<Note>(this)

  for (const { id } of this) {
    note.load(\`/api/notes/\${id}\`) // runs every render, loads only when id changes
    yield note.loading ? <p>Loading…</p>
      : note.error ? <p role="alert">{note.error.message}</p>
      : <article><h1>{note.data!.title}</h1><p>{note.data!.body}</p></article>
  }
}`} />
    <p>
      The signal ends the request when the component ends. The comparison with <code>key</code> drops a response that
      arrives after the URL has already changed, so a slow earlier request cannot overwrite a newer one. On the server the
      view stays in its loading shape and no request is made.
    </p>
    <Note kind="tip">
      <p>
        In an Ajo Kit application, a page usually receives its data from a route loader on the server instead;
        see <a href="/docs/kit/loaders">Loaders</a>. A clove like this one suits data a component fetches for itself.
      </p>
    </Note>

    <H2 id="composition">Composition</H2>
    <p>
      Cloves compose by calling each other with the same host. Here <code>saved</code> builds a “saved 3 minutes ago” label
      on top of a <code>clock</code>:
    </p>
    <Code lang="ts" title="src/cloves/saved.ts" code={`import type { Host } from 'ajo'

/** The current time, refreshed on an interval while the component is mounted. */
export const clock = (host: Host, { every = 1000 } = {}) => {

  const view = { now: Date.now() }

  if (typeof document != 'undefined' && host.nodeType == 1) {
    const id = setInterval(() => host.next(() => { view.now = Date.now() }), every)
    host.signal.addEventListener('abort', () => clearInterval(id))
  }

  return view
}

/** When a draft was last saved, as a label that stays current. */
export const saved = (host: Host) => {

  const time = clock(host, { every: 30_000 })

  const view = {
    at: null as number | null,
    mark() { host.next(() => { view.at = Date.now() }) },
    get label() {
      if (view.at == null) return 'Not saved yet'
      const minutes = Math.floor((time.now - view.at) / 60_000)
      return minutes < 1 ? 'Saved just now' : \`Saved \${minutes} min ago\`
    },
  }

  return view
}`} />
    <p>
      Because cloves are ordinary function calls, conditional calls are fine. Return a value of the same shape on the
      other branch so the loop does not need to care:
    </p>
    <Code lang="tsx" code={`const Editor: Stateful<{ autosave?: boolean }> = function* ({ autosave }) {

  const status = autosave ? saved(this) : { label: '' }

  while (true) yield <p class="status">{status.label}</p>
}`} />

    <H2 id="shared">Shared state across components</H2>
    <p>
      State shared by several components is a clove over module-level state. The module keeps a <code>Set</code> of hosts,
      mutations call <code>next()</code> on each of them, and each host leaves the set through its own signal.
    </p>
    <Code lang="ts" title="src/cloves/pins.ts" code={`import type { Host } from 'ajo'

const pinned = new Set<string>()
const hosts = new Set<Host>()

/** Pinned notes, shared by every component that calls pins(this). */
export const pins = (host: Host) => {

  if (typeof document != 'undefined' && host.nodeType == 1) {
    hosts.add(host)
    host.signal.addEventListener('abort', () => hosts.delete(host))
  }

  return {
    get count() { return pinned.size },
    has: (id: string) => pinned.has(id),
    toggle(id: string) {
      if (!pinned.delete(id)) pinned.add(id)
      for (const each of hosts) each.next()
    },
  }
}`} />
    <Code lang="tsx" code={`const PinButton: Stateful<{ id: string }> = function* () {
  const p = pins(this)
  for (const { id } of this) yield (
    <button aria-pressed={p.has(id) ? 'true' : 'false'} set:onclick={() => p.toggle(id)}>Pin</button>
  )
}

const PinCount: Stateful = function* () {
  const p = pins(this)
  while (true) yield <span>{p.count} pinned</span>
}`} />
    <Note kind="caution" title="Module state on a server">
      <p>
        Module state lives as long as the module. In the browser that is the page; in a server process it would be
        shared by every request. Keep shared cloves to state that belongs in the browser, and keep the guard that stops
        server renders from subscribing.
      </p>
    </Note>

    <H2 id="anti-patterns">Anti-patterns</H2>
    <Code lang="ts" code={`// A dispose function: cleanup belongs to host.signal.
const bad1 = (host: Host) => { /* … */ return () => cleanup() }

// A copy: the component keeps a snapshot that never changes.
const bad2 = (host: Host) => ({ ...state })

// A use prefix suggests React’s rules, which do not exist here.
const useBad3 = (host: Host) => { }

// A leak: nothing stops the interval when the component ends.
setInterval(() => host.next(), 1000)

// No host.signal and no AbortError filter.
fetch(url).catch(e => host.next(() => error = e))`} />

    <H2 id="catalog">Ready-made cloves</H2>
    <p>
      The <code>ajo-cloves</code> package collects ready-made cloves for interaction, focus and sensing.
      Applications and component libraries import only the behaviors they need. The <a href="/docs/packages/cloves">Cloves
      catalog</a> lists them.
    </p>

    <Cards items={[
      ['/docs/packages/cloves', 'Cloves catalog', 'Ready-made behaviors from the ajo-cloves package.'],
      ['/docs/ajo/lifecycle', 'Lifecycle', 'Signals, cleanup and resets, which cloves build on.'],
      ['/docs/ajo/server-rendering', 'Server rendering', 'Why cloves must stay inert on the server.'],
    ]} />

    <Source href="https://github.com/cristianfalcone/ajo/blob/main/LLMs.md" label="LLMs.md in cristianfalcone/ajo (Cloves)" />
  </>
)
