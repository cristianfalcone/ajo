import { Cards, Code, H2, Note, Source } from '../../../docs/ui'

export default () => (
  <>
    <p>
      Want to reuse stateful behavior across components without memorizing hook rules? In Ajo, a generator’s setup runs
      once, so ordinary functions and closures already work. All shared logic needs is <code>this.signal</code> for
      cleanup and <code>this.next()</code> to trigger a render.
    </p>
    <p>
      We call that pattern a <strong>clove</strong> (since <em>ajo</em> means garlic, and a bulb is made of cloves): a
      plain function that receives the component’s host and returns a live object. There is no special runtime, no
      registry, and no rule against calling one inside an <code>if</code>.
    </p>

    <H2 id="first">Your first clove</H2>
    <Code lang="tsx" title="src/cloves/pointer.ts" code={`import type { Host } from 'ajo'

/** Tracks the pointer position while the component is mounted. */
export const pointer = (host: Host) => {

  const pos = { x: 0, y: 0 }

  if (typeof document != 'undefined' && host.nodeType == 1) // safe during SSR
    document.addEventListener('pointermove',
      e => host.next(() => { pos.x = e.clientX; pos.y = e.clientY }),
      { signal: host.signal }) // auto-cleaned on unmount or reset

  return pos
}`} />
    <Code lang="tsx" code={`const Cursor: Stateful = function* () {
  const pos = pointer(this) // call once before the loop
  while (true) yield <p>{pos.x}, {pos.y}</p>
}`} />
    <p>
      Call the clove once in setup, keep the returned object, and read its fields inside your render loop like any
      other variable.
    </p>

    <H2 id="rules">The six rules of a good clove</H2>
    <p>Follow these six habits so every clove stays predictable, SSR-safe, and leak-free:</p>
    <ol>
      <li>
        <strong>Signature is <code>{'(host, options?) => view'}</code>.</strong> Always take <code>host</code> first,
        and group optional settings into one object with defaults.
      </li>
      <li>
        <strong>Clean up only via <code>host.signal</code>.</strong> Pass <code>{'{ signal: host.signal }'}</code> to
        listeners and fetches, or register an <code>abort</code> handler for timers and observers. Never return a
        manual dispose function: tying teardown to <code>host.signal</code> makes unmount and resets work automatically.
      </li>
      <li>
        <strong>Update state inside <code>host.next(fn)</code>.</strong> Mutate the view inside <code>fn</code> so
        unmounted hosts safely ignore late updates (see <a href="/technology/ajo/lifecycle#next-rules">the rules of
        this.next()</a>).
      </li>
      <li>
        <strong>Keep the returned object stable.</strong> Mutate properties in place rather than returning fresh
        copies, and use getters for derived values. Name state as nouns (<code>open</code>, <code>data</code>) and
        actions as verbs (<code>load</code>, <code>start</code>).
      </li>
      <li>
        <strong>Take per-render inputs via a method in the loop.</strong> If a clove reacts to changing args, expose a
        method called inside the loop that skips work when its input has not changed.
      </li>
      <li>
        <strong>Stay harmless during server rendering.</strong> Guard DOM access with{' '}
        <code>{"typeof document != 'undefined' && host.nodeType == 1"}</code> and still return the same view shape so
        components can call cloves unconditionally on server and client alike.
      </li>
    </ol>
    <p>
      Skip the <code>use</code> prefix when naming cloves: call them <code>pointer</code> or <code>loader</code>,
      because React’s hook restrictions do not exist here.
    </p>

    <H2 id="host-type">Typing cloves with Host</H2>
    <p>
      Import <code>Host</code> from <code>ajo</code> to accept any stateful component’s <code>this</code>. Pass a
      specific DOM element generic whenever a clove needs element-specific fields:
    </p>
    <Code lang="ts" code={`import type { Host } from 'ajo'

const focus = (host: Host) => { /* host.signal, host.next(), host.addEventListener()… */ }
const input = (host: Host<HTMLInputElement>) => host.value`} />

    <H2 id="loader">Reacting to changing args: a keyed loader</H2>
    <p>
      When a clove depends on an arg that can change over time, call its update method inside the loop. The clove
      remembers the last key and ignores duplicate calls or stale responses:
    </p>
    <Code lang="tsx" title="src/cloves/loader.ts" code={`import type { Host } from 'ajo'

/** Fetches JSON for a URL, reloading only when the URL changes. */
export const loader = <T,>(host: Host) => {

  let key: string | undefined

  const q = {
    data: null as T | null,
    error: null as Error | null,
    loading: false,
    load(url: string) {
      if (url == key) return // unchanged input: do nothing
      key = url
      q.loading = true
      q.data = q.error = null
      if (typeof document == 'undefined' || host.nodeType != 1) return // SSR: stay in loading shape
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
    note.load(\`/api/notes/\${id}\`) // called every render, fetches only when id changes
    yield note.loading ? <p>Loading…</p>
      : note.error ? <p role="alert">{note.error.message}</p>
      : <article><h1>{note.data!.title}</h1><p>{note.data!.body}</p></article>
  }
}`} />
    <Note kind="tip" title="Using Ajo Kit?">
      <p>
        In a Kit app, page data usually comes from a server <a href="/technology/kit/loaders">route loader</a> instead. Use a
        client clove like this when a widget fetches extra data on its own.
      </p>
    </Note>

    <H2 id="composition">Composing cloves together</H2>
    <p>
      Cloves compose simply by passing the same <code>host</code> along. Here <code>saved</code> builds a live “Saved 3
      min ago” label on top of a <code>clock</code> clove:
    </p>
    <Code lang="ts" title="src/cloves/saved.ts" code={`import type { Host } from 'ajo'

/** Current timestamp, updated on an interval while mounted. */
export const clock = (host: Host, { every = 1000 } = {}) => {

  const view = { now: Date.now() }

  if (typeof document != 'undefined' && host.nodeType == 1) {
    const id = setInterval(() => host.next(() => { view.now = Date.now() }), every)
    host.signal.addEventListener('abort', () => clearInterval(id))
  }

  return view
}

/** Tracks when a draft was last saved as a live label. */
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
    <p>And because cloves are ordinary functions, conditional calls work without tricks:</p>
    <Code lang="tsx" code={`const Editor: Stateful<{ autosave?: boolean }> = function* ({ autosave }) {

  const status = autosave ? saved(this) : { label: '' }

  while (true) yield <p class="status">{status.label}</p>
}`} />

    <H2 id="shared">Sharing browser state across components</H2>
    <p>
      Want two unrelated components on the page to stay in sync? Keep a module-level <code>Set</code> of subscribed
      hosts, call <code>next()</code> on every subscriber when data changes, and unsubscribe each host via{' '}
      <code>host.signal</code>:
    </p>
    <Code lang="ts" title="src/cloves/pins.ts" code={`import type { Host } from 'ajo'

const pinned = new Set<string>()
const hosts = new Set<Host>()

/** Pinned note IDs shared across every component calling pins(this). */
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
    <Note kind="caution" title="Keep shared module state in the browser">
      <p>
        On a server, module-level variables are shared across every visitor’s requests. Use this pattern strictly for
        client-side UI state, and always keep the browser guard so server renders never subscribe.
      </p>
    </Note>

    <H2 id="anti-patterns">Mistakes to avoid</H2>
    <Code lang="ts" code={`// Do not return a dispose function: wire cleanup to host.signal instead.
const bad1 = (host: Host) => { /* … */ return () => cleanup() }

// Do not return a spread copy: the component gets a frozen snapshot.
const bad2 = (host: Host) => ({ ...state })

// Do not prefix with "use": there are no React hook rules here.
const useBad3 = (host: Host) => { }

// Do not leak timers: always clear them on host.signal abort.
setInterval(() => host.next(), 1000)

// Do not forget host.signal and AbortError filtering on fetches.
fetch(url).catch(e => host.next(() => error = e))`} />

    <H2 id="catalog">Ready-made cloves</H2>
    <p>
      Before writing your own, check <a href="/technology/ajo/packages/cloves">ajo-cloves</a>: it already ships battle-tested
      cloves for focus management, dismissal, controlled inputs, and DOM observers.
    </p>

    <Cards items={[
      ['/technology/ajo/packages/cloves', 'Cloves catalog', 'Ready-made UI behaviors in ajo-cloves.'],
      ['/technology/ajo/lifecycle', 'Lifecycle', 'How this.signal, cleanup, and resets work under the hood.'],
      ['/technology/ajo/server-rendering', 'Server rendering', 'Why cloves guard browser APIs during SSR.'],
    ]} />

    <Source href="https://github.com/cristianfalcone/ajo/blob/main/packages/ajo/LLMs.md" />
  </>
)
