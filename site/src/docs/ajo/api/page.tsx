import { Cards, Code, H2, H3, Note, Source, Table } from '../../ui'

export default () => (
  <>
    <p>
      This page lists every export declared in the TypeScript definitions of the <code>ajo</code> package, version 0.1.35,
      with its signature. The entry points are <code>ajo</code>, <code>ajo/context</code>, <code>ajo/html</code> and the JSX
      runtime, <code>ajo/jsx-runtime</code> with its twin <code>ajo/jsx-dev-runtime</code>. Types are imported from <code>ajo</code> with <code>import type</code>.
    </p>

    <H2 id="ajo">ajo</H2>
    <Table
      head={['Export', 'Signature', 'Description']}
      rows={[
        [
          <code>render</code>,
          <code>{'render(h: Children, el: ParentNode, child?: ChildNode | null, ref?: ChildNode | null): void'}</code>,
          <>Reconciles the children of <code>el</code> with <code>h</code>, from <code>child</code> (default: <code>el.firstChild</code>) up to, but not including, <code>ref</code> (default: the end). Nodes outside that range are not touched.</>,
        ],
        [
          <code>stateful</code>,
          <code>{'stateful<TArgs extends Args, TTag extends string = DefaultTag>(fn: (this: Host<ElementType<TTag>, TArgs>, args: TArgs) => Iterator<Children>, is?: TTag): Stateful<TArgs, TTag>'}</code>,
          <>Sets <code>fn.is</code> when a tag is given and returns <code>fn</code> itself, typed so that <code>this</code> is the host of that tag.</>,
        ],
        [
          <code>defaults</code>,
          <code>{'{ tag: string }'}</code>,
          <>The host tag for stateful components without <code>is</code>. Starts as <code>'div'</code>.</>,
        ],
      ]}
    />
    <p>
      <code>render(null, el)</code> empties <code>el</code> and ends the stateful components that were inside it.
      Calling <code>render</code> again on the same container updates it in place.
    </p>
    <H3 id="default-tag">Changing the default host tag</H3>
    <p>
      The browser and server renderers each read their own <code>defaults</code>, so change both, before rendering. To make
      the types follow, augment the <code>Defaults</code> interface; <code>Stateful</code> then types <code>this</code> with the new
      element by default.
    </p>
    <Code lang="ts" title="src/defaults.ts" code={`import { defaults } from 'ajo'
import { defaults as serverDefaults } from 'ajo/html'

defaults.tag = 'section'
serverDefaults.tag = 'section'

declare module 'ajo' {
  interface Defaults { tag: 'section' }
}`} />

    <H2 id="context">ajo/context</H2>
    <Table
      head={['Export', 'Signature', 'Description']}
      rows={[
        [
          <code>context</code>,
          <code>{'context<T>(fallback?: T): { (): T; <V extends T>(value: V): V }'}</code>,
          <>Creates a context. Call the result without arguments to read the nearest value, or with a value to write it for the calling component and its descendants; a write returns the value. Reads return <code>fallback</code> when neither the component nor an ancestor wrote one.</>,
        ],
        [
          <code>current</code>,
          <code>{'current(): Host<object, any> | null'}</code>,
          'The stateful component whose render is in progress, or null. During server rendering it is the protocol-only host.',
        ],
      ]}
    />
    <p>
      Context functions only work during a render. Outside one, a read returns the fallback and a write is ignored.
      See <a href="/docs/ajo/context">Context</a>.
    </p>

    <H2 id="html">ajo/html</H2>
    <Table
      head={['Export', 'Signature', 'Description']}
      rows={[
        [<code>render</code>, <code>{'render(h: Children): string'}</code>, 'Renders to an HTML string.'],
        [<code>html</code>, <code>{'html(h: Children, emit: (chunk: string) => void): void'}</code>, <>Renders to HTML chunks, calling <code>emit</code> with each one in document order.</>],
        [<code>defaults</code>, <code>{'{ tag: string }'}</code>, <>The host tag for stateful components during server rendering, and the tag that replaces an invalid tag name. Starts as <code>'div'</code>.</>],
      ]}
    />
    <p>
      Both functions are synchronous. Stateful components run once and are finished right after;
      see <a href="/docs/ajo/server-rendering">Server rendering</a> for the output rules.
    </p>

    <H2 id="jsx-runtime">ajo/jsx-runtime</H2>
    <p>
      The compiler imports these when the JSX import source is <code>ajo</code>; application code rarely calls
      them. <code>ajo/jsx-dev-runtime</code> exports the same functions.
    </p>
    <Table
      head={['Export', 'Signature', 'Description']}
      rows={[
        [<code>jsx</code>, <code>{'jsx(type: Type, args: Args | null, key?: string | number): VNode'}</code>, <>Creates an element. The args object becomes the element: <code>nodeName</code> and <code>key</code> are added to it.</>],
        [<><code>jsxs</code>, <code>jsxDEV</code></>, 'Same as jsx.', 'The names the compiler uses for static children and development builds.'],
        [<code>Fragment</code>, <code>{'Fragment({ children }): children'}</code>, <>Returns its children; the target of <code>{'<>…</>'}</code>.</>],
        [<code>JSX</code>, 'Namespace', <><code>IntrinsicElements</code>, <code>ElementChildrenAttribute</code> and <code>LibraryManagedAttributes</code> for type-checking JSX.</>],
      ]}
    />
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
      Inside a stateful component, <code>this</code> is the host: a DOM element, typed from the component’s tag, with these
      members added. A <code>ref</code> on the component receives the same object.
    </p>
    <Table
      head={['Member', 'Type', 'Description']}
      rows={[
        [<code>{'[Symbol.iterator]()'}</code>, <code>{'Iterator<TArgs>'}</code>, <>Yields the live args object on every iteration. <code>for…of this</code> uses it.</>],
        [<code>signal</code>, <code>AbortSignal</code>, 'Aborts when the component ends. Each run of the generator gets a new one.'],
        [<code>next</code>, <code>{'(): undefined'}</code>, 'Renders the component again.'],
        [<code>next</code>, <code>{'<R>(fn: (this: Host, args: TArgs) => R): R'}</code>, <>Calls <code>fn</code> with the current args, renders again and returns what <code>fn</code> returned. Does nothing when the host is not connected or is ending; does not render re-entrantly.</>],
        [<code>throw</code>, <code>{'(value?: unknown) => void'}</code>, 'Throws value into this component, then into its ancestors, until one catches it; rethrows it if none does.'],
        [<code>return</code>, <code>{'(deep?: boolean) => void'}</code>, <>Ends the generator: <code>finally</code> blocks run and the signal aborts. <code>deep</code> defaults to <code>true</code> and ends stateful descendants too; <code>false</code> ends only this component.</>],
      ]}
    />
    <p>
      During server rendering, the host is not an element: it only has the iterator, <code>signal</code>, <code>next</code>, <code>return</code> and <code>throw</code>.
      There, <code>next</code> and <code>return</code> do nothing and <code>throw</code> rethrows immediately.
    </p>
    <H3 id="component-properties">Component properties</H3>
    <Table
      head={['Property', 'Type', 'Description']}
      rows={[
        [<code>is</code>, <code>TTag</code>, <>The host tag. Optional when <code>TTag</code> is the default tag, required otherwise.</>],
        [<code>attrs</code>, <code>{'Partial<PropertySetter<TTag> & CommonAttrs> & Args'}</code>, <>Default host attributes and <code>set:</code> properties. An <code>attr:</code> value written in JSX replaces the default of the same name.</>],
        [<code>args</code>, <code>{'Partial<TArgs>'}</code>, 'Default args, overridden by the args written in JSX.'],
      ]}
    />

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
      name, special or not, is an ordinary arg.
    </p>

    <H2 id="types">Types</H2>
    <Table
      head={['Type', 'Definition']}
      rows={[
        [<code>{'Stateless<TArgs = {}>'}</code>, <code>{'(args: TArgs) => Children'}</code>],
        [<code>{'Stateful<TArgs = {}, TTag = DefaultTag>'}</code>, <>A function with <code>{'this: Host<ElementType<TTag>, TArgs>'}</code> that takes <code>TArgs</code> and returns <code>{'Iterator<Children>'}</code>, plus <code>is</code>, <code>attrs</code> and <code>args</code>.</>],
        [<code>{'Component<TArgs = {}>'}</code>, <code>{'Stateless<TArgs> | Stateful<TArgs>'}</code>],
        [<code>{'Host<TElement = HTMLElement, TArgs = Args>'}</code>, <>The element type combined with the host members above. Written for <a href="/docs/ajo/cloves#host-type">cloves</a>.</>],
        [<code>{'WithChildren<T = {}>'}</code>, <><code>T</code> with an optional <code>children</code>.</>],
        [<code>Children</code>, <><code>unknown</code>: anything renderable.</>],
        [<code>Args</code>, <code>{'Record<string, unknown>'}</code>],
        [<code>VNode</code>, <code>{'{ nodeName: Type; children?: Children; [key: string]: unknown }'}</code>],
        [<code>Type</code>, <>A tag name, any string, a <code>Stateless</code> or a <code>Stateful</code>.</>],
        [<code>Tag</code>, <code>{'keyof (HTMLElementTagNameMap & SVGElementTagNameMap)'}</code>],
        [<code>{'ElementType<TTag>'}</code>, <>The DOM element type for an HTML or SVG tag; <code>object</code> for any other.</>],
        [<code>{'SpecialAttrs<TElement>'}</code>, <><code>key</code>, <code>skip</code>, <code>memo</code>, <code>ref</code> and <code>children</code>.</>],
        [<code>{'PropertySetter<TTag>'}</code>, <>A <code>set:name</code> entry for every property of the tag’s element type.</>],
        [<code>AttrSetter</code>, <>Any <code>{'attr:${string}'}</code> name.</>],
        [<code>CommonAttrs</code>, <><code>class</code>, <code>style</code> and <code>xmlns</code>.</>],
        [<code>{'StatefulArgs<TArgs, TTag>'}</code>, <>What JSX accepts on a stateful component: special attributes, with <code>ref</code> receiving the host, <code>set:</code> properties, <code>attr:</code> names and its args.</>],
        [<code>ElementChildrenAttribute</code>, <code>{'{ children: Children }'}</code>],
        [<><code>HTMLIntrinsicElements</code>, <code>IntrinsicElements</code></>, <>The JSX element table: for every <code>Tag</code>, its <code>set:</code> properties, special attributes, common attributes and any other attribute.</>],
        [<code>{'ManagedAttributes<C, P>'}</code>, <>Selects <code>StatefulArgs</code> for generator components and <code>P</code> for the rest. Used as <code>JSX.LibraryManagedAttributes</code>.</>],
        [<><code>Defaults</code>, <code>DefaultTag</code></>, <>An interface to augment, and the tag it yields: <code>Defaults['tag']</code> when set, <code>'div'</code> otherwise.</>],
      ]}
    />
    <p>
      Component args must be assignable to <code>Args</code>, so declare them with a <code>type</code> alias rather than
      an <code>interface</code>.
    </p>

    <Cards items={[
      ['/docs/ajo/components', 'Components', 'How these pieces fit together in practice.'],
      ['/docs/ajo/rendering', 'Rendering', 'Attributes, properties and the special attributes.'],
      ['/docs/ajo/lifecycle', 'Lifecycle', 'signal, next, throw and return in use.'],
    ]} />

    <Source href="https://github.com/cristianfalcone/ajo/blob/main/README.md" label="README.md in cristianfalcone/ajo" />
  </>
)
