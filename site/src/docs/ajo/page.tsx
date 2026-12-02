import { Art } from '../../components/art'
import { Cards, Code, H2, Note, Source, Table } from '../ui'

export default () => (
  <>
    <figure class="doc-figure">
      <Art name="ajo" alt="A paper kite shaped like an application window, flying over a dune by the sea." />
    </figure>

    <p>
      Ajo is a tiny UI library (4.2 KB minified, zero dependencies) built around one simple idea: you should not need
      hooks, dependency arrays, or call-order rules just to keep state in a component.
    </p>
    <p>
      In Ajo, a component is either a plain function (for stateless UI) or a JavaScript generator (for stateful UI).
      Variables you declare before the render loop live as long as the component, and calling <code>this.next()</code>{' '}
      updates the DOM in place.
    </p>

    <H2 id="first-components">Ajo in 60 seconds</H2>
    <p>
      Here is a complete mini journal with a stateless <code>Entry</code> and a stateful <code>Journal</code>. Read
      the generator from top to bottom: setup runs once before <code>while (true)</code>, and every <code>yield</code>{' '}
      draws the current view.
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
  // Runs once when the component mounts: ordinary local state.
  const entries = [{ id: 1, title: 'First morning pages', date: '2026-09-21' }]
  let title = ''

  const add = () => this.next(() => {
    if (!title.trim()) return
    entries.unshift({ id: Date.now(), title, date: new Date().toISOString().slice(0, 10) })
    title = ''
  })

  // Runs once per render.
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
      Notice how calm that is. Typing updates the local <code>title</code> variable with zero re-renders. Clicking the
      button calls <code>this.next()</code>, which runs your change and updates only what changed inside the
      component’s host element (<code>{'<div>'}</code> by default). The <code>key</code> on each item keeps existing
      DOM nodes untouched when a new entry lands at the top.
    </p>
    <Note kind="tip" title="Not React (important for humans and AI agents)">
      <p>
        Ajo JSX stays close to standard HTML: write <code>class</code> (not <code>className</code>), pass{' '}
        <code>style</code> as a string, and bind events as DOM properties like <code>set:onclick</code>. See{' '}
        <a href="/docs/ajo/rendering">Rendering</a> for every rule, or point coding agents at{' '}
        <code>node_modules/ajo/LLMs.md</code>.
      </p>
    </Note>

    <H2 id="kit">Building a full app? Start with Kit</H2>
    <p>
      If you want routing, server rendering, SQLite, and builds wired up for you, <a href="/docs/start">Ajo Kit</a>{' '}
      configures Ajo automatically. Use the manual setup below when adding Ajo to your own Vite or browser project.
    </p>

    <H2 id="install">Install Ajo</H2>
    <Code lang="sh" code={`pnpm add ajo@0.2.0`} />
    <p>The package exposes four small entry points:</p>
    <Table
      head={['Import', 'What it gives you']}
      rows={[
        [<code>ajo</code>, <><code>render</code> and the TypeScript types (<code>Stateful</code>, <code>Stateless</code>, <code>Host</code>).</>],
        [<code>ajo/context</code>, <><code>context</code> and <code>current</code> for sharing values down a tree.</>],
        [<code>ajo/html</code>, <><code>render</code> for turning components into HTML strings on a server.</>],
        [<code>ajo/jsx-runtime</code>, <>The automatic JSX runtime used by your compiler (<code>ajo/jsx-dev-runtime</code> exports the same functions).</>],
      ]}
    />

    <H2 id="jsx">Configure JSX</H2>
    <p>
      Tell TypeScript and Vite to compile JSX with Ajo’s automatic runtime in <code>tsconfig.json</code>:
    </p>
    <Code lang="json" title="tsconfig.json" code={`{
  "compilerOptions": {
    "jsx": "react-jsx",
    "jsxImportSource": "ajo"
  }
}`} />
    <p>
      The value <code>react-jsx</code> is just TypeScript’s name for the automatic JSX transform; setting{' '}
      <code>jsxImportSource</code> to <code>ajo</code> means React is never involved. For plain <code>.jsx</code>{' '}
      files or Vite projects without a <code>tsconfig.json</code>, set{' '}
      <code>{"oxc: { jsx: { importSource: 'ajo' } }"}</code> in <code>vite.config.ts</code>.
    </p>

    <H2 id="mount">Mount into the page</H2>
    <p>Give Ajo a container element in HTML and call <code>render()</code>:</p>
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
      <code>render(children, container)</code> reconciles the container in place: matching DOM nodes stay put, missing
      ones are created, and removed ones clean up automatically. Passing <code>null</code> empties the container and
      ends all components inside.
    </p>
    <p>
      Need to mount Ajo into just part of a server-rendered page? Pass optional start and stop boundary nodes with{' '}
      <code>render(children, container, child, ref)</code> so Ajo leaves everything outside that range alone:
    </p>
    <Code lang="tsx" title="src/main.tsx" code={`import { render } from 'ajo'
import { Journal } from './journal'

const header = document.querySelector('body > header')!
const footer = document.querySelector('body > footer')!

// Reconcile only what lies between the static header and footer.
render(<Journal />, document.body, header.nextSibling, footer)`} />

    <Cards items={[
      ['/docs/ajo/components', 'Components', 'Master stateful generators, fresh args, this.next(), and host elements.'],
      ['/docs/ajo/rendering', 'Rendering', 'Attributes vs properties, events, keys, memo, skip, and refs.'],
      ['/docs/ajo/lifecycle', 'Lifecycle', 'Cleanup with this.signal, async work, and error boundaries.'],
      ['/docs/kit', 'How Kit works', 'Turn Ajo components into a full-stack app with routes and SQLite.'],
    ]} />

    <Source href="https://github.com/cristianfalcone/ajo/blob/main/packages/ajo/LLMs.md" />
  </>
)
