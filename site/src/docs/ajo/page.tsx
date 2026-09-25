import { Art } from '../../components/art'
import { Cards, Code, H2, Note, Source, Table } from '../ui'

export default () => (
  <>
    <figure class="doc-figure">
      <Art name="ajo" alt="A paper kite shaped like an application window, flying over a dune by the sea." />
    </figure>

    <p>
      Ajo is a small library for building user interfaces with JSX and JavaScript generators. A component is either a
      plain function or a generator function, and Ajo updates the page in place, reusing the DOM nodes that are already
      there. This page sets up a project, configures JSX and renders a first pair of components. It describes
      version 0.1.35 of the <code>ajo</code> package.
    </p>

    <H2 id="install">Install the package</H2>
    <p>Ajo is a single package with no runtime dependencies.</p>
    <Code lang="sh" code={`npm install ajo@0.1.35`} />
    <p>Or, with pnpm:</p>
    <Code lang="sh" code={`pnpm add ajo@0.1.35`} />
    <p>You import from the first three entry points; your build tool imports the JSX runtime.</p>
    <Table
      head={['Import', 'Contains']}
      rows={[
        [<code>ajo</code>, <><code>render</code>, <code>stateful</code>, <code>defaults</code> and the TypeScript types.</>],
        [<code>ajo/context</code>, <><code>context</code> and <code>current</code>, for values shared down a tree.</>],
        [<code>ajo/html</code>, <><code>render</code> and <code>html</code>, which turn components into HTML on a server.</>],
        [<code>ajo/jsx-runtime</code>, <>The automatic JSX runtime. <code>ajo/jsx-dev-runtime</code> exports the same functions.</>],
      ]}
    />

    <H2 id="jsx">Configure JSX</H2>
    <p>
      Ajo uses the <strong>automatic JSX runtime</strong>: the compiler turns every JSX expression into a call to a
      function it imports from <code>ajo/jsx-runtime</code> on its own. Components never import anything to use JSX.
      Tell your tools that the JSX import source is <code>ajo</code>.
    </p>
    <p>With Vite 8 or newer, which transforms code with Oxc:</p>
    <Code lang="ts" title="vite.config.ts" code={`import { defineConfig } from 'vite'

export default defineConfig({
  oxc: {
    jsx: { importSource: 'ajo' },
  },
})`} />
    <p>With Vite 7 and earlier, which use esbuild:</p>
    <Code lang="ts" title="vite.config.ts" code={`import { defineConfig } from 'vite'

export default defineConfig({
  esbuild: {
    jsx: 'automatic',
    jsxImportSource: 'ajo',
  },
})`} />
    <p>
      TypeScript needs the same information to check JSX and to resolve element types in your editor. The
      value <code>react-jsx</code> is only TypeScript’s name for the automatic runtime mode; the import source decides which
      library provides it, and nothing here involves React.
    </p>
    <Code lang="json" title="tsconfig.json" code={`{
  "compilerOptions": {
    "jsx": "react-jsx",
    "jsxImportSource": "ajo"
  }
}`} />
    <p>
      Other build tools take the same two settings: <code>jsx</code> set to <code>react-jsx</code> or <code>automatic</code> (the
      name depends on the tool) and <code>jsxImportSource</code> set to <code>ajo</code>.
    </p>
    <Note kind="tip" title="Not React">
      <p>
        Ajo’s JSX stays close to HTML. Write <code>class</code>, not <code>className</code>; <code>style</code> is a
        string; events are DOM properties such as <code>set:onclick</code>. The <a href="/docs/ajo/rendering">Rendering</a> page
        covers each rule.
      </p>
    </Note>

    <H2 id="mount">Mount an application</H2>
    <p>Give the page an element to render into and load a module script:</p>
    <Code lang="html" title="index.html" code={`<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="UTF-8">
  <meta name="viewport" content="width=device-width, initial-scale=1.0">
  <title>Journal</title>
</head>
<body>
  <div id="root"></div>
  <script type="module" src="/src/main.tsx"></script>
</body>
</html>`} />
    <Code lang="tsx" title="src/main.tsx" code={`import { render } from 'ajo'
import { Journal } from './journal'

render(<Journal />, document.getElementById('root')!)`} />
    <p>
      The call <code>render(children, container)</code> reconciles the container’s child nodes with the JSX you pass:
      it reuses nodes that match, creates the missing ones and removes the rest. Mounting and updating are the same
      operation, so calling <code>render</code> again on the same container updates it in place, and
      a call with <code>null</code> empties the container and ends the components that were inside.
    </p>
    <p>
      Two optional arguments limit the work to a range of the container’s children.
      With <code>render(children, container, child, ref)</code>, Ajo starts at the node <code>child</code> and stops before
      the node <code>ref</code>, leaving everything outside the range untouched. This helps when a container also holds
      content Ajo does not manage, or when only part of some server-rendered HTML should be taken over.
    </p>
    <Code lang="tsx" title="src/main.tsx" code={`import { render } from 'ajo'
import { Journal } from './journal'

const header = document.querySelector('body > header')!
const footer = document.querySelector('body > footer')!

// Reconcile only what lies between the static header and footer.
render(<Journal />, document.body, header.nextSibling, footer)`} />

    <H2 id="first-components">A first pair of components</H2>
    <p>
      A <strong>stateless</strong> component is a function from its args to JSX. A <strong>stateful</strong> component
      is a generator function: variables declared before its loop hold the component’s state, and every pass through
      the loop yields what it shows. Calling <code>this.next()</code> applies a change and renders the component again.
    </p>
    <Code lang="tsx" title="src/journal.tsx" code={`import type { Stateful, Stateless } from 'ajo'

type EntryArgs = { title: string; date: string }

const Entry: Stateless<EntryArgs> = ({ title, date }) => (
  <article class="entry">
    <h2>{title}</h2>
    <time datetime={date}>{date}</time>
  </article>
)

export const Journal: Stateful = function* () {

  const entries = [{ id: 1, title: 'First morning pages', date: '2026-09-21' }]
  let title = ''

  const add = () => this.next(() => {
    if (!title.trim()) return
    entries.unshift({ id: Date.now(), title, date: new Date().toISOString().slice(0, 10) })
    title = ''
  })

  while (true) yield (
    <>
      <input
        placeholder="Title of a new entry"
        set:value={title}
        set:oninput={e => title = (e.target as HTMLInputElement).value}
      />
      <button set:onclick={add}>Add entry</button>
      <ul>
        {entries.map(entry => (
          <li key={entry.id}>
            <Entry title={entry.title} date={entry.date} />
          </li>
        ))}
      </ul>
    </>
  )
}`} />
    <p>
      Ajo wraps each stateful component in a <strong>host</strong> element, a <code>{'<div>'}</code> unless you choose
      another tag, and <code>this</code> inside the generator is that element. Typing into the input only updates the
      local <code>title</code> variable. The button calls <code>this.next()</code>, which runs the update and renders
      the list again. The <code>key</code> on each list item lets Ajo keep every entry’s DOM node when a new entry is
      added at the top.
    </p>

    <H2 id="kit">With Ajo Kit</H2>
    <p>
      An Ajo Kit application comes set up for Ajo. Its project setup includes the JSX configuration, and Kit calls
      the render functions for you, on the server and in the browser, for every route. If you are building an
      application rather than adding Ajo to an existing page, start with <a href="/docs/kit">Project setup</a>.
    </p>

    <Cards items={[
      ['/docs/ajo/components', 'Components', 'Args, the render loop, this.next() and the host element.'],
      ['/docs/ajo/rendering', 'Rendering', 'Attributes, properties, events, keys and the special attributes.'],
      ['/docs/ajo/server-rendering', 'Server rendering', 'Render the same components to HTML with ajo/html.'],
      ['/docs/kit', 'Ajo Kit', 'Turn components into a routed application with server data.'],
    ]} />

    <Source href="https://github.com/cristianfalcone/ajo/blob/main/LLMs.md" label="LLMs.md in cristianfalcone/ajo (Setup)" />
  </>
)
