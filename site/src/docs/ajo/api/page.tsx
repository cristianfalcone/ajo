import { Cards, Code, H2, Note, Source, Table } from '../../ui'

export default () => (
  <>
    <p>
      The entry points are <code>ajo</code>, <code>ajo/context</code>, <code>ajo/html</code> and the JSX runtime,{' '}
      <code>ajo/jsx-runtime</code> with its twin <code>ajo/jsx-dev-runtime</code>. The README’s API reference lists every
      export and the members of the stateful host, and the package’s <code>types.d.ts</code> declares each signature and
      type. This page covers what those leave implicit. Types are imported from <code>ajo</code> with{' '}
      <code>import type</code>.
    </p>

    <H2 id="ajo">ajo</H2>
    <Code lang="ts" code={`render(h: Children, el: ParentNode, child?: ChildNode | null, ref?: ChildNode | null): void`} />
    <p>
      <code>render</code> reconciles the children of <code>el</code> with <code>h</code>, from <code>child</code>{' '}
      (default: <code>el.firstChild</code>) up to, but not including, <code>ref</code> (default: the end). Nodes outside
      that range are not touched. <code>render(null, el)</code> empties <code>el</code> and ends the stateful components
      that were inside it. Calling <code>render</code> again on the same container updates it in place.
    </p>

    <H2 id="context">ajo/context</H2>
    <p>
      <code>context(fallback)</code> returns a function: call it without arguments to read the nearest value, or with a
      value to write it for the calling component and its descendants. Context functions only work during a render.
      Outside one, a read returns the fallback and a write is ignored. <code>current()</code> returns the stateful
      component whose render is in progress, or <code>null</code>; during server rendering it is the protocol-only host.
      See <a href="/docs/ajo/context">Context</a>.
    </p>

    <H2 id="html">ajo/html</H2>
    <p>
      <code>render(h)</code> returns an HTML string synchronously. Stateful components run once and are finished right
      after; see <a href="/docs/ajo/server-rendering">Server rendering</a> for the output rules.
    </p>

    <H2 id="jsx-runtime">ajo/jsx-runtime</H2>
    <p>
      The compiler imports <code>jsx</code>, <code>jsxs</code>, <code>jsxDEV</code> and <code>Fragment</code> when the JSX
      import source is <code>ajo</code>; application code rarely calls them. The args object becomes the element, with{' '}
      <code>nodeName</code> and <code>key</code> added to it.
    </p>
    <Code lang="tsx" code={`import { jsx } from 'ajo/jsx-runtime'

jsx('button', { class: 'save', children: 'Save' }) // the same as <button class="save">Save</button>`} />
    <Note>
      <p>
        Ajo marks each element that <code>jsx</code> creates. Any other object, including one with the same shape, for
        example parsed from JSON, is rendered as text rather than as an element.
      </p>
    </Note>

    <H2 id="host">The stateful host</H2>
    <p>
      Inside a stateful component, <code>this</code> is the host: a DOM element, typed from the component’s tag, with the
      iterator, <code>signal</code>, <code>next</code>, <code>throw</code> and <code>return</code> added. A{' '}
      <code>ref</code> on the component receives the same object, and <a href="/docs/ajo/lifecycle">Lifecycle</a> shows
      each member in use. A component picks its tag with <code>is</code> and default host attributes with{' '}
      <code>attrs</code>; an <code>attr:</code> value written in JSX replaces the default of the same name.
    </p>
    <p>
      During server rendering, the host is not an element: it only has the iterator, <code>signal</code>,{' '}
      <code>next</code>, <code>return</code> and <code>throw</code>. There, <code>next</code> and <code>return</code> do
      nothing and <code>throw</code> rethrows immediately.
    </p>

    <H2 id="special-attributes">Special attributes</H2>
    <Table
      head={['Attribute', 'Type', 'On an element', 'On a stateful component']}
      rows={[
        [<code>key</code>, <code>string | number</code>, 'Identifies it among its siblings.', 'Identifies the host.'],
        [<code>memo</code>, <code>unknown</code>, <>Skips updates while unchanged: an array is compared item by item, any other value with <code>===</code>; <code>memo</code> alone renders once.</>, 'The same, for renders of the parent.'],
        [<code>skip</code>, <code>boolean</code>, 'Ajo leaves its children alone.', 'The component does not render.'],
        [<code>ref</code>, <code>{'(el: TElement | null) => void'}</code>, 'Receives the element, and null when it is removed.', 'Receives the host, and null when it is removed.'],
        [<code>set:name</code>, 'The property’s type', 'Assigns the DOM property.', 'Assigns the DOM property on the host.'],
        [<code>attr:name</code>, <code>unknown</code>, 'Not special on elements.', 'Sets an HTML attribute on the host.'],
      ]}
    />
    <p>
      <code>class</code> and <code>style</code> accept <code>string | boolean | null</code>, and <code>xmlns</code> a string. On a stateless component, every
      name, special or not, is an ordinary arg. Component args must be assignable to <code>Args</code>;{' '}
      <a href="/docs/ajo/components#typescript">TypeScript</a> shows how to declare them.
    </p>

    <Cards items={[
      ['/docs/ajo/components', 'Components', 'How these pieces fit together in practice.'],
      ['/docs/ajo/rendering', 'Rendering', 'Attributes, properties and the special attributes.'],
      ['/docs/ajo/lifecycle', 'Lifecycle', 'signal, next, throw and return in use.'],
    ]} />

    <Source href={[
      'https://github.com/cristianfalcone/ajo/blob/main/packages/ajo/README.md#api-reference',
      'https://github.com/cristianfalcone/ajo/blob/main/packages/ajo/types.d.ts',
    ]} />
  </>
)
