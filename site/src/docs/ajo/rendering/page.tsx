import { Cards, Code, H2, H3, Note, Source, Table } from '../../ui'

export default () => (
  <>
    <p>
      Ajo’s JSX is written close to HTML. Names on an element become HTML attributes, a <code>set:</code> prefix
      assigns a DOM property instead, and a handful of special attributes control how Ajo updates the element. This
      page covers each of them, and how Ajo decides which DOM nodes to keep when a tree renders again.
    </p>

    <H2 id="attributes">Attributes and properties</H2>
    <p>
      Ajo is HTML-first: apart from the special attributes described below, every name you write on an element becomes
      an HTML attribute. Prefix a name with <code>set:</code> to assign the DOM property of that name instead, as in <code>element.value = text</code>. The difference
      matters for values the browser keeps apart from the markup.
    </p>
    <Code lang="tsx" code={`<input value="Untitled" />            // attribute: the initial value only
<input set:value={title} />           // property: follows your state on every render

<input type="checkbox" checked />     // attribute: initially checked
<input type="checkbox" set:checked={done} />

<video set:currentTime={0} set:muted />`} />
    <p>
      Use a property whenever the page should reflect state after the user has interacted with it. Once someone types
      into an input, its <code>value</code> attribute no longer describes what it shows; <code>set:value</code> does.
    </p>
    <H3 id="events">Events</H3>
    <p>
      Event handlers are DOM properties too, so they always use <code>set:</code>, as in <code>set:onclick</code>, <code>set:oninput</code> and <code>set:onsubmit</code>. Ajo
      assigns the function to the element’s property, which holds one handler per event.
      For several listeners, or listener options, call <code>addEventListener</code> with <code>{'{ signal: this.signal }'}</code> in
      a stateful component; <a href="/docs/ajo/lifecycle#signal">Lifecycle</a> shows how.
    </p>
    <Code lang="tsx" code={`<form set:onsubmit={(e: SubmitEvent) => { e.preventDefault(); save() }}>
  <textarea set:value={text} set:oninput={e => text = (e.target as HTMLTextAreaElement).value} />
  <button>Save</button>
</form>`} />
    <p>
      When a name disappears from the JSX between two renders, Ajo removes the attribute, or
      assigns <code>undefined</code> to the property for a <code>set:</code> name.
    </p>

    <H2 id="class-style">Class and style</H2>
    <p>
      <code>class</code> and <code>style</code> are plain strings. Ajo has no object or array syntax for either; TypeScript
      reports one as an error. Build the string with a template literal, or with a helper such as
      the <code>clsx</code> package if you already like it. Ajo does not need one.
    </p>
    <Code lang="tsx" code={`<li class={\`entry \${pinned ? 'pinned' : ''}\`}>…</li>
<li class={clsx('entry', { pinned })}>…</li>          // clsx is optional

<span style="color: var(--muted)">draft</span>
<span style={\`width: \${progress}%\`} />`} />

    <H2 id="booleans">Boolean attributes</H2>
    <p>
      <code>true</code> writes an attribute with an empty value. <code>false</code>, <code>null</code> and <code>undefined</code> remove
      it. Other values are converted to strings by the browser.
    </p>
    <Code lang="tsx" code={`<input type="checkbox" checked disabled />   // checked="" disabled=""
<button disabled={false}>Save</button>          // no disabled attribute
<button aria-pressed={pinned ? 'true' : 'false'}>Pin</button>`} />
    <Note kind="caution" title="ARIA values">
      <p>
        Attributes whose value is the text <code>"false"</code>, such as <code>aria-pressed</code> and <code>aria-expanded</code>, need the
        string. A boolean <code>false</code> removes the attribute instead of writing it.
      </p>
    </Note>

    <H2 id="reconciliation">How Ajo updates the DOM</H2>
    <p>
      Ajo reconciles in place. When a container renders, Ajo walks its existing child nodes in order, alongside the new
      children, and looks for a node it can reuse for each one:
    </p>
    <ul>
      <li>Text reuses the next text node and changes its content only if it differs.</li>
      <li>
        An element reuses the next element with the same tag name. An element with a <code>key</code> is first looked
        up by that key among the container’s children, wherever it currently is.
      </li>
      <li>
        A node that was rendered with a key is only reused for the same key. A node without one, such as an element
        that came from server HTML, can be taken over by any element with the same tag.
      </li>
      <li>
        A stateful component’s host is only reused for the same component. Swapping one component for another at the
        same position creates a new host, even when both use a <code>div</code>, so state never passes between them.
      </li>
      <li>When nothing matches, Ajo creates a node.</li>
    </ul>
    <p>
      Reused and new nodes are moved into place. Whatever is left over at the end is removed, and the components inside
      it are ended: their <code>finally</code> blocks run, their signals abort and their refs receive <code>null</code>.
    </p>
    <p>
      On each element, Ajo compares the attributes with the previous render of that element and writes only the ones
      that changed. The first time it takes over an existing element, for example one rendered on the server, it also
      removes attributes the JSX doesn’t mention, so stale markup does not survive hydration.
    </p>
    <H3 id="focus">Focus while reordering</H3>
    <p>
      Moving a DOM node that contains the focused element makes it lose focus. When a reorder would move such a node,
      Ajo moves the nodes around it instead, so an input keeps focus while the list it lives in is sorted or filtered.
    </p>

    <H2 id="keys">Lists and keys</H2>
    <p>
      Give each item in a list a <code>key</code> that is unique among its siblings: a string or a number, usually a
      record id. Keys let Ajo find the same node again when items are added, removed or reordered.
    </p>
    <Code lang="tsx" code={`import type { Stateless } from 'ajo'

type Note = { id: string; title: string }

const Notes: Stateless<{ notes: Note[] }> = ({ notes }) => (
  <ul>
    {notes.map(note => <li key={note.id}>{note.title}</li>)}
  </ul>
)`} />
    <p>
      Without keys, Ajo matches items by position. For plain rows that costs extra DOM work. For rows that are stateful
      components, or that hold focus or typed text, state stays with the position: when an item is removed, the item
      after it takes over its row, state included. On a stateful component, <code>key</code> applies to its
      host: <code>{'<NoteEditor key={note.id} note={note} />'}</code>.
    </p>
    <p>
      Changing a key tells Ajo that an item is a different one. The old node is removed and a new one is created,
      which is also a direct way to give a component fresh state.
    </p>

    <H2 id="memo">memo</H2>
    <p>
      <code>memo</code> lets an element skip work while its dependencies stay the same. While they are unchanged, Ajo
      leaves the element alone entirely: its attributes, its children and the components inside it are not updated.
    </p>
    <Table
      head={['Form', 'Updates when']}
      rows={[
        [<code>{'memo={[a, b]}'}</code>, <>Any item changes, compared one by one with <code>===</code>, or the length changes.</>],
        [<code>{'memo={value}'}</code>, <>The value changes, compared with <code>===</code>.</>],
        [<code>memo</code>, 'Never. The element renders once.'],
      ]}
    />
    <Code lang="tsx" code={`<article memo={[note.id, note.updated]}>
  <h2>{note.title}</h2>
  <p>{note.excerpt}</p>
</article>

<footer memo>Written with Ajo</footer>`} />
    <p>
      An element always renders in full the first time Ajo sees it, including when it takes over server-rendered
      HTML. On a stateful component, <code>memo</code> applies to the host: renders of the parent skip the component while
      the value is unchanged, but the component’s own <code>this.next()</code> still renders it.
    </p>
    <Note kind="caution">
      <p>
        A memoized subtree keeps everything from the render that last updated it, including <code>set:</code> event
        handlers and the closures they captured. List every value the subtree shows among its dependencies.
      </p>
    </Note>

    <H2 id="skip">skip</H2>
    <p>
      <code>skip</code> keeps Ajo out of an element’s children. The element’s own attributes and <code>set:</code> properties
      still update, but its content belongs to someone else, typically a library that manages its own DOM.
    </p>
    <Code lang="tsx" title="src/words-chart.tsx" code={`import type { Stateful } from 'ajo'
import { createChart, type Chart } from './chart' // your wrapper around a charting library

export const WordsChart: Stateful<{ days: number[] }> = function* () {

  let chart = null as Chart | null

  this.signal.addEventListener('abort', () => chart?.destroy())

  for (const { days } of this) {
    chart?.update(days)
    yield <div class="chart" skip ref={el => { if (el && !chart) chart = createChart(el, days) }} />
  }
}`} />
    <p>
      Properties that fill an element from a string, <code>set:innerHTML</code> and <code>set:textContent</code>,
      need <code>skip</code> as well. Without it, Ajo reconciles the element’s children against the JSX, which has none, and
      clears what the property inserted.
    </p>
    <Code lang="tsx" code={`<div class="entry-body" set:innerHTML={trustedHtml} skip />`} />
    <Note kind="caution" title="skip is not sanitization">
      <p>
        Ajo inserts whatever string you assign to <code>set:innerHTML</code>. Pass only HTML you produced yourself or
        sanitized first, never raw user input.
      </p>
    </Note>

    <H2 id="refs">ref</H2>
    <p>
      <code>ref</code> takes a callback that receives the element. Ajo calls it when the element is first rendered, and
      again on later renders when you pass a different function; an inline arrow function is a new function each time,
      so it runs on every render. When the element is removed, the last callback receives <code>null</code>.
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
      The callback runs while Ajo updates the element, before its children render. For work that needs the finished
      DOM, schedule it after the render, as shown below. A <code>ref</code> on a stateful component receives its host,
      with <code>next()</code> and the other host members; see <a href="/docs/ajo/components#refs">Components</a>.
    </p>

    <H2 id="svg">SVG</H2>
    <p>
      Ajo creates each element in its parent’s namespace unless the element has an <code>xmlns</code>. Set it on the
      root <code>{'<svg>'}</code>, and every element inside inherits the SVG namespace. Without it, the browser creates an
      unknown HTML element that draws nothing.
    </p>
    <Code lang="tsx" code={`const Leaf = () => (
  <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" width="24" height="24" aria-hidden="true">
    <path d="M5 21c8 0 14-6 14-16C9 5 5 11 5 21Z" fill="none" stroke="currentColor" />
  </svg>
)`} />

    <H2 id="after-render">Work after a render</H2>
    <p>
      Ajo renders synchronously: when a call to <code>render()</code> returns, the DOM is up to date, and so it is
      after <code>this.next()</code> called from an event handler. Inside a component, queue a microtask before the <code>yield</code>; it
      runs once the current render has finished.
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

    <H2 id="special-attributes">Special attributes at a glance</H2>
    <Table
      head={['Attribute', 'On an element', 'On a stateful component']}
      rows={[
        [<code>key</code>, 'Identifies it among its siblings.', 'Identifies the host.'],
        [<code>memo</code>, 'Skips updates while unchanged.', 'Skips updates from the parent while unchanged.'],
        [<code>skip</code>, 'Leaves its children alone.', 'Leaves the host’s children alone; the component does not render.'],
        [<code>ref</code>, 'Receives the element, then null.', 'Receives the host, then null.'],
        [<code>set:name</code>, 'Assigns a DOM property.', 'Assigns a DOM property on the host.'],
        [<code>attr:name</code>, 'Not special on elements.', 'Sets an HTML attribute on the host.'],
      ]}
    />
    <p>On a stateless component, all of these are ordinary args.</p>

    <Cards items={[
      ['/docs/ajo/components', 'Components', 'Stateless and stateful components, args and the host.'],
      ['/docs/ajo/lifecycle', 'Lifecycle', 'Signals, cleanup, async work and error boundaries.'],
      ['/docs/ajo/server-rendering', 'Server rendering', 'What ajo/html writes, and how the browser takes over.'],
    ]} />

    <Source href="https://github.com/cristianfalcone/ajo/blob/main/README.md" label="README.md in cristianfalcone/ajo" />
  </>
)
