import { Cards, Code, H2, H3, Source, Table } from '../../ui'

export default () => (
  <>
    <p>
      Ajo has two kinds of components. A <strong>stateless</strong> component is a function that turns its args into
      something to render. A <strong>stateful</strong> component is a generator function: it keeps its state in ordinary
      local variables and yields a new tree every time it renders. Both are used from JSX in the same way, and both
      receive everything written on them as one object, their <strong>args</strong>.
    </p>

    <H2 id="stateless">Stateless components</H2>
    <p>
      A stateless component receives its args and returns anything Ajo can render: JSX, text, numbers, arrays
      or <code>null</code>. Ajo calls it every time the tree around it renders. It has no instance and no element of its
      own; its result takes its place in the tree.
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
      Everything written on a stateless component arrives in its args, including <code>key</code>, <code>memo</code> and <code>ref</code>. Those
      names only have a special meaning on elements and on stateful components, so a stateless component that should
      honor one applies it to an element it returns:
    </p>
    <Code lang="tsx" code={`type RowArgs = { key: string; title: string; deps?: unknown }

// key and memo arrive as ordinary args: apply them to the returned element.
const Row: Stateless<RowArgs> = ({ key, title, deps }) => <li key={key} memo={deps}>{title}</li>

<ul>
  {entries.map(entry => <Row key={entry.id} title={entry.title} deps={[entry.updated]} />)}
</ul>`} />
    <p>
      When a component returns something other than the list item, key the element around it
      instead: <code>{'<li key={entry.id}><Entry … /></li>'}</code>.
    </p>

    <H2 id="stateful">Stateful components</H2>
    <p>
      A stateful component is a generator function. Ajo creates a <strong>host</strong> element for it, a <code>{'<div>'}</code> by
      default, and renders whatever the generator yields inside that element. Inside the generator, <code>this</code> is
      the host: a real DOM element with a few extra members.
    </p>
    <Code lang="tsx" title="src/draft.tsx" code={`import type { Stateful } from 'ajo'

export const Draft: Stateful = function* () {

  // Before the loop: runs once, when the component first renders.
  let text = ''
  let saves = 0

  const edit = (e: Event) => this.next(() => text = (e.target as HTMLTextAreaElement).value)
  const save = () => this.next(() => saves++)

  // The loop: one pass per render.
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
      The shape of the function is the model. State and handlers live <strong>before the loop</strong>, in closures
      that last as long as the component. Values derived from state are computed <strong>inside the loop</strong>, fresh
      on every render. There is no dependency list and no special storage: <code>text</code> is a variable.
    </p>
    <H3 id="render-steps">How a render moves the generator</H3>
    <p>
      Each render resumes the generator and runs it to its next <code>yield</code>; the yielded value becomes the
      host’s content. On the first render that includes everything before the loop. Code placed after
      a <code>yield</code> runs at the start of the following render, not right after this one.
    </p>
    <p>
      Because the component is an ordinary generator, <code>yield</code> may also appear outside a loop, for example in
      a first phase before it. Every render advances the generator by one <code>yield</code>, whether it was requested
      with <code>this.next()</code> or caused by the parent rendering again with new args.
    </p>

    <H2 id="next">Rendering again with this.next()</H2>
    <p>
      Assigning a variable does not update the page. Call <code>this.next(fn)</code>: Ajo runs <code>fn</code>, renders the
      component again, synchronously, and returns what <code>fn</code> returned. The callback receives the current args,
      and <code>this.next()</code> without a callback renders again with no change.
    </p>
    <Code lang="tsx" code={`const add = () => this.next(({ step = 1 }) => count += step) // returns the new count

const later = () => this.next(async () => {
  saving = true              // applied before this render
  await save(text)
  this.next(() => saving = false) // after an await, render again explicitly
})`} />
    <p>
      An async callback returns its promise. Only the part before its first <code>await</code> is applied to the render
      that <code>next()</code> performs; changes made after an <code>await</code> need another <code>this.next()</code>. After the component
      has been removed, <code>next()</code> does nothing, so late callbacks are safe; <a href="/docs/ajo/lifecycle#next-rules">Lifecycle</a> lists
      the exact rules.
    </p>

    <H2 id="args">Args in the render loop</H2>
    <p>
      Ajo keeps one args object per stateful component and updates its fields before every render. There are three ways
      to read it, and each suits a different need.
    </p>
    <p>
      <strong>The parameter</strong>, destructured, gives the values of the first render: use it for setup
      code. <strong>A <code>for…of this</code> loop</strong> yields the args on every render; destructuring in the loop head
      gives fresh bindings each time.
    </p>
    <Code lang="tsx" code={`type GoalArgs = { start: number; step?: number }

const Goal: Stateful<GoalArgs> = function* ({ start }) {

  let words = start                         // the parameter: read once, for setup

  for (const { step = 100 } of this) {      // fresh args on every render
    yield <button set:onclick={() => this.next(() => words += step)}>Goal: {words} words (+{step})</button>
  }
}`} />
    <p>
      <strong>Without <code>const</code></strong>, <code>for ({'{ title }'} of this)</code> assigns to variables declared
      in the parameter instead. Handlers created once, before the loop, then read the current value.
    </p>
    <Code lang="tsx" code={`const Share: Stateful<{ title: string }> = function* ({ title }) {

  // Created once, but reads the outer title, which the loop keeps current.
  const copy = () => navigator.clipboard.writeText(title)

  for ({ title } of this) yield <button set:onclick={copy}>Copy “{title}”</button>
}`} />
    <p>
      When a component needs no args in its loop, <code>while (true)</code> is enough. The args object itself is live: a
      generator that keeps the parameter whole, as <code>function* (args)</code>, always finds the current values
      in <code>args.title</code>. Only destructuring copies the values of a moment.
    </p>

    <H2 id="host">The host element</H2>
    <p>
      Three properties on the generator function configure its host. <code>is</code> picks the tag, <code>attrs</code> sets
      default host attributes and <code>args</code> sets default args. The <code>stateful()</code> helper
      sets <code>is</code> and infers the type of <code>this</code> in one step.
    </p>
    <Code lang="tsx" title="src/notebook.tsx" code={`import type { Stateful } from 'ajo'
import { stateful } from 'ajo'

type Args = { title: string; limit?: number }

export const Notebook: Stateful<Args, 'section'> = function* () {
  for (const { title, limit = 20 } of this) yield <h2>{title} (latest {limit})</h2>
}

Notebook.is = 'section'                  // host tag, default div
Notebook.attrs = { class: 'notebook' }   // default host attributes
Notebook.args = { limit: 20 }            // default args

// The same host, without repeating 'section':
export const Shelf = stateful(function* ({ title }: Args) {
  while (true) yield <h2>{title}</h2>
}, 'section')`} />
    <p>
      <code>{'<Notebook title="Travel" />'}</code> renders <code>{'<section class="notebook"><h2>Travel (latest 20)</h2></section>'}</code>.
      Without <code>is</code>, the host uses <code>defaults.tag</code>, which is <code>div</code>; the <a href="/docs/ajo/api#default-tag">API reference</a> shows
      how to change it.
    </p>

    <H3 id="host-or-args">What goes to the host</H3>
    <p>Written on a stateful component, a few names configure the host. Everything else, children included, becomes an arg.</p>
    <Table
      head={['Written as', 'Goes to', 'Effect']}
      rows={[
        [<code>key</code>, 'Host', 'Identifies the component among its siblings.'],
        [<code>memo</code>, 'Host', 'Skips updates from the parent while its value is unchanged.'],
        [<code>skip</code>, 'Host', 'Ajo leaves the host’s children alone; the component does not render.'],
        [<code>ref</code>, 'Host', 'Receives the host element, or null when it is removed.'],
        [<code>set:name</code>, 'Host', 'Assigns a DOM property on the host.'],
        [<code>attr:name</code>, 'Host', 'Sets an HTML attribute on the host.'],
        ['Anything else', 'Args', <>Available through the parameter, <code>for…of this</code> and <code>this.next(fn)</code>.</>],
      ]}
    />
    <Code lang="tsx" code={`<Notebook
  title="Travel"                    // arg
  attr:id="travel"                  // host attribute
  set:onkeydown={onKeydown}         // host property
  key={notebook.id}                 // host key
/>`} />
    <p>
      An <code>attr:</code> value replaces the default from <code>attrs</code> of the same name rather than merging with it,
      so <code>attr:class</code> overrides <code>class: 'notebook'</code>.
    </p>

    <H2 id="refs">Refs to stateful components</H2>
    <p>
      A <code>ref</code> on a stateful component receives the host with its
      extra members: <code>next()</code>, <code>throw()</code> and <code>return()</code>. That lets code outside the component ask it to render again.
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

    <H2 id="fragments">Fragments inside the host</H2>
    <p>
      A stateful component already has an element of its own. Yield a fragment, <code>{'<>…</>'}</code>, to place several
      children directly in the host. Yielding a <code>{'<div>'}</code> instead nests a second element inside the first; to
      style the host itself, give it <code>attrs</code> or a different tag.
    </p>
    <Code lang="tsx" code={`// <div><h2>Today</h2><ul>…</ul></div>
while (true) yield (
  <>
    <h2>Today</h2>
    <ul>{items}</ul>
  </>
)`} />

    <H2 id="typescript">TypeScript</H2>
    <Table
      head={['Type', 'Use it for']}
      rows={[
        [<code>{'Stateless<Args>'}</code>, 'A function component. Args default to an empty object.'],
        [<code>{'Stateful<Args, Tag>'}</code>, <>A generator component. <code>Tag</code> types the host and <code>this</code>; it defaults to <code>div</code>.</>],
        [<code>{'WithChildren<Args>'}</code>, <>Adds an optional <code>children</code> arg.</>],
        [<code>{'ThisParameterType<typeof C>'}</code>, 'The host type of a stateful component, for refs.'],
        [<code>Host</code>, <>Any stateful host; see <a href="/docs/ajo/cloves#host-type">Cloves</a>.</>],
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

Timer.is = 'time' // required: the type names a host other than div

let timer: ThisParameterType<typeof Timer> | null = null // HTMLTimeElement plus next(), throw(), return()`} />
    <p>A few details make the types work smoothly:</p>
    <ul>
      <li>
        Declare args with a <code>type</code> alias, not an <code>interface</code>. Args must be assignable
        to <code>{'Record<string, unknown>'}</code>, which interfaces are not.
      </li>
      <li>
        When the type names a host tag other than <code>div</code>, <code>is</code> becomes a required property. Assign it
        after the function, or use <code>stateful(fn, tag)</code>, which sets it for you.
      </li>
      <li>
        Annotate a generator with <code>Stateful</code> or wrap it with <code>stateful()</code> so <code>this</code> is typed.
      </li>
      <li>
        TypeScript narrows <code>let note: Note | null = null</code> to <code>null</code> and does not see assignments made
        later in callbacks. Write <code>let note = null as Note | null</code> for state that callbacks fill in.
      </li>
    </ul>

    <Cards items={[
      ['/docs/ajo/rendering', 'Rendering', 'Attributes, properties, keys, memo, skip and refs.'],
      ['/docs/ajo/lifecycle', 'Lifecycle', 'Cleanup, async work, error boundaries and resets.'],
      ['/docs/ajo/cloves', 'Cloves', 'Share stateful logic between components.'],
      ['/docs/ajo/api', 'API reference', 'Every export, host member and type.'],
    ]} />

    <Source href="https://github.com/cristianfalcone/ajo/blob/main/README.md" label="README.md in cristianfalcone/ajo" />
  </>
)
