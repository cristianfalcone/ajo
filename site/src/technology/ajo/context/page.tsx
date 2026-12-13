import { Cards, Code, H2, Note, Source, Table } from '../../../docs/ui'

export default () => (
  <>
    <p>
      Passing a theme, the current user, or an active workspace through five layers of components gets old fast.
      Ajo’s <code>context()</code> lets any stateful component provide a value once so every component beneath it can
      read it directly.
    </p>

    <H2 id="create">One function to read and write</H2>
    <p>
      Import <code>context(fallback)</code> from <code>ajo/context</code>. It returns a single function: call it with{' '}
      <strong>no arguments to read</strong>, or <strong>with a value to write</strong> (which also returns what you
      wrote). If nobody above wrote a value, reading returns the fallback.
    </p>
    <Code lang="ts" title="src/contexts.ts" code={`import { context } from 'ajo/context'

export type Theme = 'paper' | 'night'

export const ThemeContext = context<Theme>('paper')
export const ReaderContext = context<{ name: string } | null>(null)`} />
    <p>
      Context functions hold no global state themselves. Values live inside each component’s own tree, so defining
      contexts at module level is completely safe across multiple trees and concurrent server renders.
    </p>

    <H2 id="example">A complete theme provider</H2>
    <p>
      Here is how it looks in practice: <code>ThemeProvider</code> writes the current theme inside its render loop, and
      both stateless and stateful children read it straight away.
    </p>
    <Code lang="tsx" title="src/theme.tsx" code={`import type { Stateful, Stateless, WithChildren } from 'ajo'
import { ThemeContext, type Theme } from './contexts'

export const ThemeProvider: Stateful<WithChildren> = function* () {

  let theme: Theme = 'paper'

  const toggle = () => this.next(() => theme = theme == 'paper' ? 'night' : 'paper')

  for (const { children } of this) {

    ThemeContext(theme) // write: every component below sees this value

    yield (
      <>
        <button set:onclick={toggle}>{theme == 'paper' ? 'Night' : 'Paper'} theme</button>
        {children}
      </>
    )
  }
}

// Stateless: just call it to read.
export const EntryTitle: Stateless<{ title: string }> = ({ title }) => (
  <h2 class={\`title title-\${ThemeContext()}\`}>{title}</h2>
)

// Stateful: read inside the loop so every render sees updates.
export const Margin: Stateful = function* () {
  while (true) {
    const theme = ThemeContext()
    yield <aside class={\`margin margin-\${theme}\`}>Notes in the margin</aside>
  }
}`} />
    <Code lang="tsx" code={`<ThemeProvider>
  <EntryTitle title="Morning pages" />
  <Margin />
</ThemeProvider>`} />
    <p>
      Clicking the button re-renders <code>ThemeProvider</code>, which writes the new theme and re-renders its subtree
      with the updated value.
    </p>

    <H2 id="read-write">Where to read and write</H2>
    <Table
      head={['Component kind', 'Can read?', 'Can write?']}
      rows={[
        ['Stateless', 'Yes', 'No'],
        ['Stateful', 'Yes, inside the render loop', 'Yes: before the loop for a constant, inside the loop for changing values'],
      ]}
    />
    <p>
      In a stateful component, always <strong>read inside the loop</strong> (a read before the loop only captures the
      very first value). For writes, put constant values before the loop and changing values inside the loop before{' '}
      <code>yield</code>:
    </p>
    <Code lang="tsx" code={`// Constant: write once before the loop.
const PrintView: Stateful<WithChildren> = function* () {
  ThemeContext('paper')
  for (const { children } of this) yield children
}

// Dynamic: write inside the loop before yielding children.
const Reader: Stateful<WithChildren<{ name: string }>> = function* () {
  for (const { name, children } of this) {
    ReaderContext({ name })
    yield children
  }
}`} />

    <H2 id="flow">How lookup works</H2>
    <ul>
      <li><strong>Downward only:</strong> writes are visible to the writer and its descendants, never to siblings or ancestors.</li>
      <li><strong>Nearest wins:</strong> reading checks the component’s own scope, walks up each stateful ancestor, and falls back to the default if none wrote a value.</li>
      <li><strong>Respects memo and skip:</strong> subtrees skipped via <code>memo</code> or <code>skip</code> keep their last read value until they render again.</li>
      <li><strong>Resets cleanly:</strong> resetting a provider with <code>return()</code> and <code>next()</code> restarts its writes from scratch too.</li>
    </ul>
    <Note kind="caution" title="Only call context during a render">
      <p>
        Context finds the active component while it is rendering. Inside an event handler, timer, or promise callback,
        reading returns the fallback and writing does nothing. Update your local state with <code>this.next()</code>{' '}
        and let the render loop write the new context value.
      </p>
    </Note>

    <H2 id="types">Multiple contexts and TypeScript</H2>
    <p>
      Every <code>context()</code> call is completely independent, so you can mix as many as you want. Always supply a
      typed fallback (like <code>null</code> for values that only exist inside a provider) so readers handle missing
      providers explicitly:
    </p>
    <Code lang="tsx" code={`const Header: Stateful = function* () {
  while (true) {
    const theme = ThemeContext()     // 'paper' | 'night'
    const reader = ReaderContext()   // { name: string } | null
    yield <header class={theme}>{reader ? \`Hello, \${reader.name}\` : 'Welcome'}</header>
  }
}`} />

    <H2 id="server">Works the same on the server</H2>
    <p>
      <code>ajo/html</code> creates the exact same context scopes during server rendering, so your provider’s initial
      value flows cleanly into server-rendered HTML. See <a href="/technology/ajo/server-rendering">Server rendering</a>.
    </p>

    <Cards items={[
      ['/technology/ajo/components', 'Components', 'Stateless functions, stateful generators, and component args.'],
      ['/technology/ajo/cloves', 'Cloves', 'Share reusable stateful behavior across components.'],
      ['/technology/ajo/api#context', 'API reference', 'Exact signatures for context() and current().'],
    ]} />

    <Source href="https://github.com/cristianfalcone/ajo/blob/main/packages/ajo/README.md" />
  </>
)
