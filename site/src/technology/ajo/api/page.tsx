import { Cards, Code, H2, Note, Source, Table } from '../../../docs/ui'

export default () => (
  <>
    <p>
      A fast, exact lookup for humans and AI agents. Ajo exports four entry points (<code>ajo</code>,{' '}
      <code>ajo/context</code>, <code>ajo/html</code>, and <code>ajo/jsx-runtime</code> with its twin{' '}
      <code>ajo/jsx-dev-runtime</code>). Import TypeScript types from <code>ajo</code> with <code>import type</code>,
      and see the linked README and <code>types.d.ts</code> for every signature.
    </p>

    <H2 id="ajo">ajo</H2>
    <Code lang="ts" code={`render(h: Children, el: ParentNode, child?: ChildNode | null, ref?: ChildNode | null): void`} />
    <p>
      Reconciles children of <code>el</code> in place from <code>child</code> (default: <code>el.firstChild</code>) up
      to, not including, <code>ref</code> (default: end of container). Nodes outside that range stay untouched. Pass{' '}
      <code>render(null, el)</code> to empty the container and tear down stateful components inside.
    </p>

    <H2 id="context">ajo/context</H2>
    <p>
      <code>context(fallback)</code> creates a getter/setter function: call with zero arguments to read the nearest
      provider’s value, or with one argument to write for this component and its descendants. Works only during a
      render (outside one, reads return the fallback and writes do nothing). <code>current()</code> returns the
      currently rendering stateful host, or <code>null</code> (during SSR, the protocol-only host). See{' '}
      <a href="/technology/ajo/context">Context</a>.
    </p>

    <H2 id="html">ajo/html</H2>
    <p>
      <code>render(h)</code> synchronously returns an HTML string. Stateful components run once up to their first{' '}
      <code>yield</code> and immediately finish. See <a href="/technology/ajo/server-rendering">Server rendering</a> for
      escaping and attribute rules.
    </p>

    <H2 id="jsx-runtime">ajo/jsx-runtime</H2>
    <p>
      Automatic JSX entry point providing <code>jsx</code>, <code>jsxs</code>, <code>jsxDEV</code>, and{' '}
      <code>Fragment</code> when <code>jsxImportSource</code> is set to <code>ajo</code>.
    </p>
    <Code lang="tsx" code={`import { jsx } from 'ajo/jsx-runtime'

jsx('button', { class: 'save', children: 'Save' }) // same as <button class="save">Save</button>`} />
    <Note title="Safe against JSON injection">
      <p>
        Ajo brands every element created by <code>jsx</code>. Plain objects with a similar shape (such as parsed JSON)
        are rendered as escaped text, never as elements.
      </p>
    </Note>

    <H2 id="host">The stateful host (this)</H2>
    <p>
      Inside a stateful generator, <code>this</code> is the host DOM element extended with the args iterator,{' '}
      <code>signal</code>, <code>next()</code>, <code>throw()</code>, and <code>return()</code> (a <code>ref</code> on
      the component receives the exact same object). Customize the host with <code>Component.is</code> (tag name) and{' '}
      <code>Component.attrs</code> (default attributes; JSX <code>attr:*</code> overrides matching defaults).
    </p>
    <p>
      During server rendering, <code>this</code> is protocol-only (not a DOM element): <code>next()</code> and{' '}
      <code>return()</code> do nothing, and <code>throw()</code> rethrows immediately.
    </p>

    <H2 id="special-attributes">Special attributes</H2>
    <Table
      head={['Attribute', 'Type', 'On an element', 'On a stateful component']}
      rows={[
        [<code>key</code>, <code>string | number</code>, 'Identifies the node among siblings.', 'Identifies the host element.'],
        [<code>memo</code>, <code>unknown</code>, <>Skips updates while unchanged (arrays compared item by item with <code>===</code>; bare <code>memo</code> renders once).</>, 'Skips parent-driven updates while unchanged.'],
        [<code>skip</code>, <code>boolean</code>, 'Leaves the element’s children untouched.', 'Skips rendering the component.'],
        [<code>ref</code>, <code>{'(el: TElement | null) => void'}</code>, 'Receives the DOM element, and null on removal.', 'Receives the host element, and null on removal.'],
        [<code>set:name</code>, 'Property type', 'Assigns the DOM property (including events like set:onclick).', 'Assigns the DOM property on the host.'],
        [<code>attr:name</code>, <code>unknown</code>, 'Regular attribute on elements.', 'Sets an HTML attribute on the host.'],
      ]}
    />
    <p>
      <code>class</code> and <code>style</code> accept <code>string | boolean | null</code>, and <code>xmlns</code>{' '}
      takes a string. On a stateless component, every attribute arrives as a plain arg. See{' '}
      <a href="/technology/ajo/components#typescript">TypeScript tips</a> for declaring component args.
    </p>

    <Cards items={[
      ['/technology/ajo/components', 'Components', 'Stateless functions, stateful generators, and args in practice.'],
      ['/technology/ajo/rendering', 'Rendering', 'Attributes, properties, events, keys, memo, skip, and refs.'],
      ['/technology/ajo/lifecycle', 'Lifecycle', 'Cleanup with this.signal, async work, and error boundaries.'],
    ]} />

    <Source href={[
      'https://github.com/cristianfalcone/ajo/blob/main/packages/ajo/README.md#api-reference',
      'https://github.com/cristianfalcone/ajo/blob/main/packages/ajo/types.d.ts',
    ]} />
  </>
)
