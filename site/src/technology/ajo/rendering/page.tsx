import { Cards, Code, H2, H3, Note, Source, Table } from '../../../docs/ui'
import Keys from './keys'

export default () => (
  <>
    <p>
      Ajo’s JSX stays as close to standard HTML as possible. You write real HTML attribute names, add <code>set:</code>{' '}
      when you want a live DOM property or event handler, and use a handful of special attributes (<code>key</code>,{' '}
      <code>memo</code>, <code>skip</code>, <code>ref</code>) to tell Ajo exactly what to update.
    </p>

    <H2 id="attributes">HTML attributes vs DOM properties</H2>
    <p>
      By default, every name you write on an element sets an <strong>HTML attribute</strong>. Prefix it with{' '}
      <code>set:</code> to assign the live <strong>DOM property</strong> instead (like <code>element.value = text</code>).
    </p>
    <p>
      Why does that matter? Once a user types into an input or toggles a checkbox, the browser ignores the initial HTML
      attribute. Use <code>set:</code> whenever your state should control the live element:
    </p>
    <Code lang="tsx" code={`<input value="Untitled" />            // HTML attribute: initial value only
<input set:value={title} />           // DOM property: stays in sync on every render

<input type="checkbox" checked />     // HTML attribute: initially checked
<input type="checkbox" set:checked={done} />

<video set:currentTime={0} set:muted />`} />
    <p>
      If you stop passing an attribute on a later render, Ajo removes it cleanly (or sets the property to{' '}
      <code>undefined</code> for a <code>set:</code> name).
    </p>

    <H3 id="events">Event handlers</H3>
    <p>
      Events are DOM properties too, so they always start with <code>set:</code>: <code>set:onclick</code>,{' '}
      <code>set:oninput</code>, <code>set:onsubmit</code>.
    </p>
    <Code lang="tsx" code={`<form set:onsubmit={(e: SubmitEvent) => { e.preventDefault(); save() }}>
  <textarea set:value={text} set:oninput={e => text = (e.target as HTMLTextAreaElement).value} />
  <button>Save</button>
</form>`} />
    <p>
      Because DOM properties hold one handler per event, reach for <code>addEventListener</code> with{' '}
      <code>{'{ signal: this.signal }'}</code> whenever you need multiple listeners or options like{' '}
      <code>passive</code> (see <a href="/technology/ajo/lifecycle#signal">Lifecycle</a>).
    </p>

    <H2 id="class-style">class and style</H2>
    <p>
      Write <code>class</code> (not <code>className</code>) and pass plain strings for both <code>class</code> and{' '}
      <code>style</code>. There is no special object syntax to learn; template literals or a helper like{' '}
      <code>clsx</code> work naturally.
    </p>
    <Code lang="tsx" code={`<li class={\`entry \${pinned ? 'pinned' : ''}\`}>…</li>
<li class={clsx('entry', { pinned })}>…</li>          // clsx is optional

<span style="color: var(--muted)">draft</span>
<span style={\`width: \${progress}%\`} />`} />

    <H2 id="booleans">Boolean attributes</H2>
    <p>
      Pass <code>true</code> to write a bare HTML attribute (like <code>disabled</code>). Pass <code>false</code>,{' '}
      <code>null</code>, or <code>undefined</code> to omit or remove it completely.
    </p>
    <Code lang="tsx" code={`<input type="checkbox" checked disabled />   // checked="" disabled=""
<button disabled={false}>Save</button>          // no disabled attribute
<button aria-pressed={pinned ? 'true' : 'false'}>Pin</button>`} />
    <Note kind="caution" title="Watch out for ARIA booleans">
      <p>
        Attributes like <code>aria-pressed</code> and <code>aria-expanded</code> expect the literal string{' '}
        <code>"false"</code>. Passing a JavaScript boolean <code>false</code> removes the attribute instead.
      </p>
    </Note>

    <H2 id="reconciliation">How Ajo updates the DOM in place</H2>
    <p>
      Instead of keeping a separate virtual DOM copy in memory, Ajo walks the real DOM children alongside your new JSX
      and reuses whatever already matches:
    </p>
    <ul>
      <li><strong>Text:</strong> reuses the existing text node and only writes to it if the string changed.</li>
      <li><strong>Elements:</strong> reuses the next element with the same tag, or finds it anywhere in the container if it has a matching <code>key</code>.</li>
      <li><strong>Keyed vs unkeyed:</strong> a keyed node is only reused for that exact key, while unkeyed nodes (such as fresh server HTML) can be adopted by any matching tag.</li>
      <li><strong>Stateful components:</strong> hosts are only reused for the exact same component function, so swapping two components never leaks state between them.</li>
      <li><strong>Cleanup:</strong> leftover nodes at the end are removed, running their <code>finally</code> blocks, aborting their signals, and passing <code>null</code> to their refs.</li>
    </ul>
    <p>
      Only attributes that changed since the previous render are written. When adopting server-rendered HTML for the
      first time, Ajo also strips any stale attributes that are not in your JSX.
    </p>

    <H3 id="focus">Focus stays put when lists reorder</H3>
    <p>
      Normally, moving a DOM node that contains the active input causes the browser to drop focus. When Ajo reorders a
      list, it moves the surrounding siblings around the focused node instead, so typing inside a live-sorted list
      never kicks your cursor out.
    </p>

    <H2 id="keys">Lists and keys</H2>
    <p>
      Give every item in a dynamic list a unique <code>key</code> (usually its database ID). Without keys, Ajo matches
      items by position, which causes extra DOM work and shifts local state or typed input onto the wrong row when an
      item is deleted.
    </p>
    <p>
      Swap the two notes below. Each editor keeps its own draft. The key tells Ajo which editor belongs to{' '}
      <strong>Beach</strong> when the order changes.
    </p>
    <Keys />
    <Code lang="tsx" code={`import type { Stateless } from 'ajo'

type Note = { id: string; title: string }

const Notes: Stateless<{ notes: Note[] }> = ({ notes }) => (
  <ul>
    {notes.map(note => <li key={note.id}>{note.title}</li>)}
  </ul>
)`} />
    <p>
      On a stateful component, <code>key</code> attaches to its host (<code>{'<NoteEditor key={note.id} note={note} />'}</code>).
      Changing a component’s key intentionally tears down the old instance and mounts a brand-new one with fresh state.
    </p>

    <H2 id="memo">Skip unchanged subtrees with memo</H2>
    <p>
      Add <code>memo</code> when a subtree is expensive or static and only needs to update when specific values change:
    </p>
    <Table
      head={['Syntax', 'Re-renders when']}
      rows={[
        [<code>{'memo={[a, b]}'}</code>, <>Any item changes by <code>===</code>, or the array length changes.</>],
        [<code>{'memo={value}'}</code>, <>The value changes by <code>===</code>.</>],
        [<code>memo</code>, 'Never after the first render.'],
      ]}
    />
    <Code lang="tsx" code={`<article memo={[note.id, note.updated]}>
  <h2>{note.title}</h2>
  <p>{note.excerpt}</p>
</article>

<footer memo>Written with Ajo</footer>`} />
    <p>
      Every element always renders once on mount (including during hydration). On a stateful component, <code>memo</code>{' '}
      skips parent-driven renders while unchanged, while the component’s own <code>this.next()</code> still updates it.
    </p>
    <Note kind="caution" title="Include everything the subtree reads">
      <p>
        A skipped subtree keeps its previous <code>set:</code> event handlers and whatever closures they captured. List
        every variable used inside the subtree in <code>memo</code>.
      </p>
    </Note>

    <H2 id="skip">Hand off children to another library with skip</H2>
    <p>
      Put <code>skip</code> on an element when a third-party charting library, map widget, or raw HTML string owns its
      children. Ajo still updates attributes and <code>set:</code> properties on the wrapper element, but leaves its
      children completely untouched.
    </p>
    <Code lang="tsx" title="src/words-chart.tsx" code={`import type { Stateful } from 'ajo'
import { createChart, type Chart } from './chart'

export const WordsChart: Stateful<{ days: number[] }> = function* () {

  let chart = null as Chart | null

  this.signal.addEventListener('abort', () => chart?.destroy())

  for (const { days } of this) {
    chart?.update(days)
    yield <div class="chart" skip ref={el => { if (el && !chart) chart = createChart(el, days) }} />
  }
}`} />
    <p>
      Always pair <code>set:innerHTML</code> or <code>set:textContent</code> with <code>skip</code>; otherwise Ajo sees
      no JSX children and wipes out what you just inserted:
    </p>
    <Code lang="tsx" code={`<div class="entry-body" set:innerHTML={trustedHtml} skip />`} />
    <Note kind="caution" title="skip does not sanitize HTML">
      <p>
        <code>set:innerHTML</code> inserts raw HTML straight into the page. Only pass markup you generated yourself or
        sanitized first, never untrusted user input.
      </p>
    </Note>

    <H2 id="refs">Grabbing DOM elements with ref</H2>
    <p>
      Pass a callback to <code>ref</code> to receive the real DOM node on mount, and <code>null</code> when it is
      removed. (An inline arrow function creates a new reference each render, so it runs on every render.)
    </p>
    <Code lang="tsx" code={`const Search: Stateful = function* () {

  let input: HTMLInputElement | null = null

  while (true) yield (
    <>
      <input type="search" ref={el => input = el} />
      <button set:onclick={() => input?.focus()}>Find</button>
    </>
  )
}`} />
    <p>
      <code>ref</code> fires while Ajo updates the element, before its children render. On a stateful component,{' '}
      <code>ref</code> receives the host with <code>next()</code> and the other host methods (see{' '}
      <a href="/technology/ajo/components#refs">Components</a>).
    </p>

    <H2 id="svg">Drawing SVG</H2>
    <p>
      Include <code>xmlns="http://www.w3.org/2000/svg"</code> on every root <code>{'<svg>'}</code> element. Child
      shapes inherit that namespace automatically; without it, the browser creates an unknown HTML tag that draws
      nothing.
    </p>
    <Code lang="tsx" code={`const Leaf = () => (
  <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" width="24" height="24" aria-hidden="true">
    <path d="M5 21c8 0 14-6 14-16C9 5 5 11 5 21Z" fill="none" stroke="currentColor" />
  </svg>
)`} />

    <H2 id="after-render">Running code right after a render</H2>
    <p>
      Ajo renders synchronously: the moment <code>render()</code> or <code>this.next()</code> returns, the DOM is
      already updated. Inside a render loop, schedule post-render DOM work (like scrolling to a new log line) with{' '}
      <code>queueMicrotask</code> right before <code>yield</code>:
    </p>
    <Code lang="tsx" code={`type Line = { id: string; text: string }

const Log: Stateful<{ lines: Line[] }> = function* () {

  let list: HTMLOListElement | null = null

  for (const { lines } of this) {
    queueMicrotask(() => list?.lastElementChild?.scrollIntoView({ block: 'nearest' }))
    yield (
      <ol ref={el => list = el}>
        {lines.map(line => <li key={line.id}>{line.text}</li>)}
      </ol>
    )
  }
}`} />

    <Cards items={[
      ['/technology/ajo/components', 'Components', 'Stateless functions, stateful generators, args, and the host element.'],
      ['/technology/ajo/lifecycle', 'Lifecycle', 'Cleanup with this.signal, async work, and error boundaries.'],
      ['/technology/ajo/server-rendering', 'Server rendering', 'How ajo/html produces HTML and hands off to the browser.'],
    ]} />

    <Source href="https://github.com/cristianfalcone/ajo/blob/main/packages/ajo/README.md" />
  </>
)
