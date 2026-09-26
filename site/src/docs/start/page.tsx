import { Art } from '../../components/art'
import { Cards, Code, H2, Note, Steps } from '../ui'

export default () => (
  <>
    <figure class="doc-figure">
      <Art name="mascot-lantern" alt="Ajo holding a small glowing lantern, lighting the way." />
    </figure>

    <p>
      This guide builds a small Ajo Kit application: a layout, a page rendered from server data, and a component
      that keeps its own state in the browser. You need <strong>Node 22.18 or newer</strong> and pnpm. Node is
      only the development host; production runs on <a href="/docs/engine">Ajo Engine</a>.
    </p>

    <H2 id="project">Create the project</H2>
    <Steps>
      <li>
        <p>
          Create a directory and a <code>package.json</code> for an ES module with two commands and the Node version it
          needs.
        </p>
        <Code lang="sh" code={`mkdir hello-ajo && cd hello-ajo`} />
        <Code lang="json" title="package.json" code={`{
  "name": "hello-ajo",
  "private": true,
  "type": "module",
  "scripts": {
    "dev": "kit dev",
    "build": "kit build"
  },
  "engines": {
    "node": ">=22.18.0"
  }
}`} />
      </li>
      <li>
        <p>
          Ajo Kit depends on <code>better-sqlite3</code>, and Vite on <code>esbuild</code>; both run install scripts,
          which recent pnpm versions only run when allowed. Allow both builds:
        </p>
        <Code lang="text" title="pnpm-workspace.yaml" code={`allowBuilds:
  better-sqlite3: true
  esbuild: true`} />
      </li>
      <li>
        <p>Install the UI library, the framework and the build tools.</p>
        <Code lang="sh" code={`pnpm add ajo@0.1.35 ajo-kit@0.3.2
pnpm add -D vite@8.0.16 typescript@6.0.3 @types/node@25.9.3`} />
      </li>
      <li>
        <p>
          Register the Kit plugin with Vite. The client entry imports the generated route graph, so it stays in
          Vite’s plugin pipeline instead of the dependency optimizer.
        </p>
        <Code lang="ts" title="vite.config.ts" code={`import { defineConfig } from 'vite'
import { kit } from 'ajo-kit/vite'

export default defineConfig({
  optimizeDeps: { exclude: ['ajo-kit/client'] },
  plugins: [...kit()],
})`} />
      </li>
      <li>
        <p>Tell TypeScript and Vite that JSX compiles to Ajo.</p>
        <Code lang="json" title="tsconfig.json" code={`{
  "compilerOptions": {
    "target": "ESNext",
    "lib": ["ESNext", "DOM"],
    "types": ["node", "vite/client"],
    "module": "ESNext",
    "moduleResolution": "bundler",
    "allowImportingTsExtensions": true,
    "isolatedModules": true,
    "noEmit": true,
    "strict": true,
    "jsx": "react-jsx",
    "jsxImportSource": "ajo"
  },
  "exclude": ["node_modules", "dist", ".ajo"]
}`} />
      </li>
      <li>
        <p>
          Give the application a document. Kit fills the three <code>ssr:</code> slots with the head, the route
          data and the rendered page; <code>/src/client</code> resolves to Kit’s client entry.
        </p>
        <Code lang="html" title="index.html" code={`<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="UTF-8">
  <meta name="viewport" content="width=device-width, initial-scale=1.0">
  <!-- ssr:head -->
</head>
<body>
  <!-- ssr:data -->
  <div id="root"><!-- ssr:root --></div>
  <script src="/src/client" type="module"></script>
</body>
</html>`} />
      </li>
    </Steps>

    <H2 id="first-route">Render the first route</H2>
    <p>
      Files under <code>src</code> become routes. A <code>layout.tsx</code> wraps every page below it, and{' '}
      <code>src/page.tsx</code> is the page for <code>/</code>.
    </p>
    <Code lang="tsx" title="src/layout.tsx" code={`import type { LayoutArgs } from 'ajo-kit'

export default ({ children }: LayoutArgs) => (
  <main>{children}</main>
)`} />
    <p>
      Next to a page, a <code>handler.ts</code> runs on the server. Its <code>page()</code> loader returns the data
      the page receives as <code>data</code>, and <code>head()</code> sets the document title.
    </p>
    <Code lang="ts" title="src/handler.ts" code={`export function page() {
  return { greeting: 'Hello from the server.' }
}

export function head() {
  return { title: 'Hello, Ajo' }
}`} />
    <Code lang="tsx" title="src/page.tsx" code={`import type { PageArgs } from 'ajo-kit'
import Counter from './counter'

export default ({ data }: PageArgs<{ greeting: string }>) => (
  <>
    <h1>{data?.greeting}</h1>
    <Counter />
  </>
)`} />

    <H2 id="state">Add a stateful component</H2>
    <p>
      A stateful component is a generator function. Variables declared before its loop live as long as the
      component; <code>this.next()</code> runs the update you pass it and renders again. It is not a page, so its file
      name is up to you.
    </p>
    <Code lang="tsx" title="src/counter.tsx" code={`import type { Stateful } from 'ajo'

const Counter: Stateful = function* () {
  let count = 0

  while (true) yield (
    <button set:onclick={() => this.next(() => count++)}>
      Clicked {count} times
    </button>
  )
}

export default Counter`} />
    <Note kind="tip">
      <p>
        Events use <code>set:onclick</code>, which assigns the DOM property. Plain attributes such as{' '}
        <code>class</code> are written as HTML attributes. <a href="/docs/ajo/rendering">Rendering</a> explains the difference.
      </p>
    </Note>

    <H2 id="run">Run it</H2>
    <Code lang="sh" code={`pnpm dev`} />
    <p>
      Kit starts a Vite development server on <a href="http://localhost:5173">http://localhost:5173</a>. The page is
      rendered on the server first, then the client takes over the same DOM and the button starts counting. Edit a
      page or layout and it updates in place.
    </p>
    <p>
      <code>pnpm build</code> prepares the production inputs in <code>.ajo/</code>: the server module graph, client
      assets and the compiler descriptor. Sealing and running them is covered in <a href="/docs/engine/run">Seal and run</a>.
    </p>

    <H2 id="next">Where to go next</H2>
    <Cards items={[
      ['/docs/ajo/components', 'Components', 'Arguments, the render loop, and when to use each kind.'],
      ['/docs/kit/routing', 'Routing', 'Dynamic segments, nested layouts and pending navigation.'],
      ['/docs/kit/actions', 'Actions', 'Handle forms and writes on the server.'],
      ['/docs/kit/database', 'Database', 'Add SQLite and migrations.'],
    ]} />
  </>
)
