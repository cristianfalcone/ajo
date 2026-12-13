import { Cards, Code, H2, H3, Source, Table } from '../../../docs/ui'

export default () => (
  <>
    <p>
      Ajo only has two kinds of components, and both are plain JavaScript. A <strong>stateless</strong> component is a
      normal function that turns inputs into JSX. A <strong>stateful</strong> component is a generator function that
      keeps state in ordinary variables and yields fresh JSX whenever it updates.
    </p>
    <p>
      From the outside, you use both the exact same way in JSX, and everything you pass on the tag arrives in one
      object called <strong>args</strong>.
    </p>

    <H2 id="stateless">Stateless components</H2>
    <p>
      Start with a stateless component whenever a piece of UI does not need its own internal memory. It takes{' '}
      <code>args</code> and returns anything Ajo can render: JSX, text, numbers, arrays, or <code>null</code>. It adds
      no extra wrapper element to the DOM.
    </p>
    <Code lang="tsx" title="src/entry.tsx" code={`import type { Stateless, WithChildren } from 'ajo'

type EntryArgs = WithChildren<{ title: string; date: string; pinned?: boolean }>

export const Entry: Stateless<EntryArgs> = ({ title, date, pinned, children }) => (
  <article class={pinned ? 'entry pinned' : 'entry'}>
    <h2>{title}</h2>
    <time datetime={date}>{date}</time>
    {children}
  </article>
)`} />
    <Code lang="tsx" code={`<Entry title="Morning pages" date="2026-09-21" pinned>
  <p>Wrote before coffee. Better than expected.</p>
</Entry>`} />
    <p>
      One subtle detail worth remembering: special names like <code>key</code>, <code>memo</code>, and <code>ref</code>{' '}
      only apply to DOM elements and stateful components. On a stateless component they arrive as regular args, so
      forward them onto the element you return (or wrap the component in a keyed element like{' '}
      <code>{'<li key={entry.id}><Entry … /></li>'}</code>):
    </p>
    <Code lang="tsx" code={`type RowArgs = { key: string; title: string; deps?: unknown }

// Forward key and memo onto the returned DOM element.
const Row: Stateless<RowArgs> = ({ key, title, deps }) => <li key={key} memo={deps}>{title}</li>

<ul>
  {entries.map(entry => <Row key={entry.id} title={entry.title} deps={[entry.updated]} />)}
</ul>`} />

    <H2 id="stateful">Stateful components</H2>
    <p>
      When a component needs memory, write a generator function. Ajo gives it a real DOM element as its{' '}
      <strong>host</strong> (a <code>{'<div>'}</code> by default) and binds <code>this</code> inside the generator to
      that host element, plus a few helpful methods like <code>this.next()</code> and <code>this.signal</code>.
    </p>
    <Code lang="tsx" title="src/draft.tsx" code={`import type { Stateful } from 'ajo'

export const Draft: Stateful = function* () {

  // Before the loop: runs once when the component mounts.
  let text = ''
  let saves = 0

  const edit = (e: Event) => this.next(() => text = (e.target as HTMLTextAreaElement).value)
  const save = () => this.next(() => saves++)

  // Inside the loop: runs once per render.
  while (true) {

    const words = text.trim() ? text.trim().split(/\\s+/).length : 0

    yield (
      <>
        <textarea set:value={text} set:oninput={edit} />
        <p>{words} words, saved {saves} times</p>
        <button set:onclick={save} disabled={!text}>Save</button>
      </>
    )
  }
}`} />
    <p>
      The position of your code <em>is</em> the lifecycle. State and event handlers live <strong>before the loop</strong>,
      so they persist for the life of the component. Derived values like <code>words</code> live{' '}
      <strong>inside the loop</strong>, so they recalculate fresh on every render. No hooks, no dependency arrays.
    </p>
    <H3 id="render-steps">How a render steps through the generator</H3>
    <p>
      Each render resumes the generator until its next <code>yield</code> and paints whatever was yielded into the
      host. On the first render, everything before the loop runs too. Any line written <em>after</em> a{' '}
      <code>yield</code> runs at the start of the <em>next</em> render, not immediately after the current one.
    </p>
    <p>
      Because it is just standard JavaScript, you can even place a one-time <code>yield</code> before a loop for an
      initial step. Every render advances by one <code>yield</code>, whether triggered by <code>this.next()</code> or
      by a parent re-rendering with new args.
    </p>

    <H2 id="next">Updating the screen with this.next()</H2>
    <p>
      Changing a local variable does not re-render by itself. Wrap your update in <code>this.next(fn)</code>: Ajo runs{' '}
      <code>fn</code>, renders the component synchronously, and returns whatever <code>fn</code> returned. Call{' '}
      <code>this.next()</code> with no callback to simply render again.
    </p>
    <Code lang="tsx" code={`const add = () => this.next(({ step = 1 }) => count += step) // callback receives current args

const later = () => this.next(async () => {
  saving = true                    // applied immediately in this render
  await save(text)
  this.next(() => saving = false)  // after an await, trigger a fresh render
})`} />
    <p>
      If your callback is <code>async</code>, everything before the first <code>await</code> updates right away; any
      state you change after an <code>await</code> needs its own <code>this.next()</code>. See{' '}
      <a href="/technology/ajo/lifecycle#next-rules">Lifecycle</a> for the full rules (including why late calls after
      unmount are safely ignored).
    </p>

    <H2 id="args">Reading fresh args in the loop</H2>
    <p>
      Ajo keeps one live <code>args</code> object per stateful component and updates its fields before each render.
      Pick whichever pattern fits your component:
    </p>
    <ul>
      <li>
        <strong>Setup values only:</strong> destructure the function parameter once (<code>{'function* ({ start })'}</code>).
      </li>
      <li>
        <strong>Fresh values every render:</strong> iterate <code>this</code> with <code>{'for (const { step = 100 } of this)'}</code>.
      </li>
      <li>
        <strong>Shared with handlers created once:</strong> omit <code>const</code> (<code>{'for ({ title } of this)'}</code>)
        so the loop updates the outer variable your handler already closes over.
      </li>
    </ul>
    <Code lang="tsx" code={`type GoalArgs = { start: number; step?: number }

const Goal: Stateful<GoalArgs> = function* ({ start }) {
  let words = start                         // read once at mount

  for (const { step = 100 } of this) {      // fresh args every render
    yield <button set:onclick={() => this.next(() => words += step)}>Goal: {words} words (+{step})</button>
  }
}`} />
    <Code lang="tsx" code={`const Share: Stateful<{ title: string }> = function* ({ title }) {
  // Created once, yet always reads the latest title updated by the loop.
  const copy = () => navigator.clipboard.writeText(title)

  for ({ title } of this) yield <button set:onclick={copy}>Copy “{title}”</button>
}`} />
    <p>
      If a component takes no args, <code>while (true)</code> is all you need. You can also keep the parameter whole as{' '}
      <code>function* (args)</code> and read <code>args.title</code> directly, since the object itself stays live.
    </p>

    <H2 id="host">Customizing the host element</H2>
    <p>
      Every stateful component renders inside its own DOM element (<code>{'<div>'}</code> by default). Change the tag
      with <code>.is</code> and set default host attributes with <code>.attrs</code>:
    </p>
    <Code lang="tsx" title="src/notebook.tsx" code={`import type { Stateful } from 'ajo'

type Args = { title: string; limit?: number }

export const Notebook: Stateful<Args, 'section'> = function* () {
  for (const { title, limit = 20 } of this) yield <h2>{title} (latest {limit})</h2>
}

Notebook.is = 'section'                  // host tag, default div
Notebook.attrs = { class: 'notebook' }   // default host attributes`} />
    <p>
      Now <code>{'<Notebook title="Travel" />'}</code> renders{' '}
      <code>{'<section class="notebook"><h2>Travel (latest 20)</h2></section>'}</code> cleanly without an extra wrapper.
    </p>

    <H3 id="host-or-args">Passing attributes directly to the host</H3>
    <p>
      On a stateful component tag, <a href="/technology/ajo/api#special-attributes">special attributes</a> talk to the host
      element, while everything else (including <code>children</code>) becomes an arg. Note that <code>attr:</code>{' '}
      replaces a matching default in <code>attrs</code> rather than merging with it.
    </p>
    <Code lang="tsx" code={`<Notebook
  title="Travel"                    // passed into args
  attr:id="travel"                  // HTML attribute on <section>
  set:onkeydown={onKeydown}         // DOM property on <section>
  key={notebook.id}                 // reconciliation key on <section>
/>`} />

    <H2 id="fragments">Use fragments inside the host</H2>
    <p>
      Since a stateful component already owns its host element, yield a fragment (<code>{'<>…</>'}</code>) when
      returning multiple children. Yielding an extra <code>{'<div>'}</code> only adds an unnecessary wrapper; style the
      host itself with <code>.is</code> and <code>.attrs</code> instead.
    </p>
    <Code lang="tsx" code={`// Renders: <div><h2>Today</h2><ul>…</ul></div>
while (true) yield (
  <>
    <h2>Today</h2>
    <ul>{items}</ul>
  </>
)`} />

    <H2 id="refs">Triggering updates from outside with refs</H2>
    <p>
      A <code>ref</code> on a stateful component gives you its host element, complete with <code>next()</code>,{' '}
      <code>throw()</code>, and <code>return()</code>. External code can trigger a re-render directly whenever needed:
    </p>
    <Code lang="tsx" code={`import type { Stateful } from 'ajo'
import { render } from 'ajo'

const notes: string[] = []

const NoteCount: Stateful = function* () {
  while (true) yield <p>{notes.length} notes</p>
}

let counter: ThisParameterType<typeof NoteCount> | null = null

render(<NoteCount ref={el => counter = el} />, document.getElementById('count')!)

export function addNote(text: string) {
  notes.push(text)
  counter?.next()
}`} />

    <H2 id="typescript">TypeScript tips</H2>
    <Table
      head={['Type', 'What it types']}
      rows={[
        [<code>{'Stateless<Args>'}</code>, 'A stateless function component (Args defaults to an empty object).'],
        [<code>{'Stateful<Args, Tag>'}</code>, <>A stateful generator component. <code>Tag</code> types <code>this</code> and defaults to <code>div</code>.</>],
        [<code>{'WithChildren<Args>'}</code>, <>Adds an optional <code>children</code> field to your args type.</>],
        [<code>{'ThisParameterType<typeof C>'}</code>, 'The full host type of a stateful component, handy for refs.'],
        [<code>Host</code>, <>Any stateful host element; used when writing <a href="/technology/ajo/cloves#host-type">Cloves</a>.</>],
      ]}
    />
    <Code lang="tsx" code={`import type { Stateful, Stateless, WithChildren } from 'ajo'

type CardArgs = WithChildren<{ title: string }>

const Card: Stateless<CardArgs> = ({ title, children }) => (
  <section class="card"><h3>{title}</h3>{children}</section>
)

type TimerArgs = { minutes: number }

const Timer: Stateful<TimerArgs, 'time'> = function* () {
  for (const { minutes } of this) yield <>{minutes} min</>
}

Timer.is = 'time' // required whenever Tag is not 'div'

let timer: ThisParameterType<typeof Timer> | null = null // HTMLTimeElement + next(), throw(), return()`} />
    <p>Four quick habits that keep TypeScript happy:</p>
    <ul>
      <li>Use <code>type</code> aliases (not <code>interface</code>) for component args so they satisfy <code>{'Record<string, unknown>'}</code>.</li>
      <li>Whenever <code>Stateful</code> specifies a custom host tag, assign <code>Component.is = 'tag'</code> right after the function.</li>
      <li>Always annotate generators with <code>Stateful</code> so <code>this</code> is typed properly.</li>
      <li>For state initialized to <code>null</code> and assigned later inside callbacks, write <code>let note = null as Note | null</code> so TypeScript does not narrow it permanently to <code>null</code>.</li>
    </ul>

    <Cards items={[
      ['/technology/ajo/rendering', 'Rendering', 'Attributes vs properties, events, keys, memo, skip, and refs.'],
      ['/technology/ajo/lifecycle', 'Lifecycle', 'Cleanup with this.signal, async work, and error boundaries.'],
      ['/technology/ajo/cloves', 'Cloves', 'Share stateful behavior as plain functions with zero hook rules.'],
      ['/technology/ajo/api', 'API reference', 'Entry points, host methods, and special attributes at a glance.'],
    ]} />

    <Source href="https://github.com/cristianfalcone/ajo/blob/main/packages/ajo/README.md" />
  </>
)
