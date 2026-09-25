import { Cards, Code, H2, Note, Source, Table } from '../../ui'

export default () => (
  <>
    <p>
      The same components that run in the browser can render to HTML on a server. <code>ajo/html</code> turns a tree
      into markup, the browser shows it before any script runs, and <code>render</code> from <code>ajo</code> then takes over
      the existing DOM instead of rebuilding it.
    </p>

    <H2 id="render">Render to a string</H2>
    <p>
      <code>render(children)</code> from <code>ajo/html</code> returns the markup as a string. Server code often imports it
      under another name, to keep it apart from the browser’s <code>render</code>.
    </p>
    <Code lang="tsx" title="server/journal.tsx" code={`import { render as toHTML } from 'ajo/html'
import { Journal } from '../src/journal'

const notes = await loadNotes()           // your data access

const html = toHTML(<Journal notes={notes} />) // a string of HTML, ready to send`} />
    <p>
      <code>html(children, emit)</code> produces the same markup in pieces, calling <code>emit</code> with each chunk in
      document order, so you can write to a response as the tree is walked.
    </p>
    <Code lang="tsx" title="server/page.tsx" code={`import { html } from 'ajo/html'
import { Journal, type Note } from '../src/journal'

export function write(res: { write(chunk: string): void }, notes: Note[]) {
  res.write('<!DOCTYPE html><html lang="en"><body><div id="root">')
  html(<Journal notes={notes} />, chunk => res.write(chunk))
  res.write('</div><script type="module" src="/main.js"></script></body></html>')
}`} />
    <p>
      Both functions are synchronous. Plain elements and text are emitted as they are reached; a stateful component’s
      markup is collected and emitted in one piece when it finishes, so an error it catches can replace its partial
      output. Nothing waits for promises: load data first and pass it in as args.
    </p>

    <H2 id="stateful">Stateful components on the server</H2>
    <p>A stateful component renders exactly once during server rendering:</p>
    <ol>
      <li>Its setup code runs, then the loop up to the first <code>yield</code>.</li>
      <li>The yielded tree is rendered inside the host, with the host’s tag, <code>attrs</code> and <code>attr:</code> values.</li>
      <li>
        The generator is finished with <code>return()</code>, so its <code>finally</code> blocks run, and then its signal
        aborts.
      </li>
    </ol>
    <p>
      On the server, <code>this</code> is not an element. It only implements the host protocol: it can be iterated for
      args, it has a <code>signal</code>, and it reads and writes context. <code>next()</code> and <code>return()</code> do nothing,
      and <code>throw()</code> rethrows its argument. Refs are never called and event handlers are never attached.
    </p>
    <p>
      Error boundaries work the same way. If rendering the yielded children throws, the error is thrown into the
      component at its <code>yield</code>; its partial markup is discarded and the fallback its <code>catch</code> block yields
      is rendered instead. Errors it does not catch go on to the stateful components around it. Apart
      from <code>finally</code> blocks, code after the first <code>yield</code> never runs on the server.
    </p>
    <Note kind="caution" title="Async work during server rendering">
      <p>
        A request started in setup code with <code>this.signal</code> is aborted as soon as the component has rendered, so
        its result never reaches the HTML. Server-rendered data has to be ready before the render starts.
      </p>
    </Note>

    <H2 id="guards">Guard browser-only code</H2>
    <p>
      Setup code runs on the server too. Anything that needs the DOM or other browser-only APIs, such as listeners
      on <code>document</code>, observers or <code>localStorage</code>, belongs behind a guard, and so does work that only
      matters in the browser, such as timers. Two checks cover it: <code>{"typeof document != 'undefined'"}</code> tells you whether there is a DOM at all, and <code>this.nodeType == 1</code> tells
      you whether the host is a real element.
    </p>
    <Code lang="tsx" title="src/draft.tsx" code={`import type { Stateful } from 'ajo'

export const Draft: Stateful = function* () {

  let text = ''

  if (typeof document != 'undefined' && this.nodeType == 1) {
    text = localStorage.getItem('draft') ?? ''
    const id = setInterval(() => localStorage.setItem('draft', text), 5000)
    this.signal.addEventListener('abort', () => clearInterval(id))
  }

  while (true) yield (
    <textarea set:value={text} set:oninput={e => text = (e.target as HTMLTextAreaElement).value} />
  )
}`} />
    <p>
      On the server this renders an empty text area; in the browser it restores the saved draft once it takes over.
      The <a href="/docs/ajo/cloves#rules">clove rules</a> apply the same guard to shared logic.
    </p>

    <H2 id="output">What the HTML contains</H2>
    <p>
      Server output follows the same rules as the browser where it can, and is careful with anything that could turn
      data into markup.
    </p>
    <Table
      head={['Input', 'Output']}
      rows={[
        ['Text and attribute values', <>Escaped: <code>{'& < > " \''}</code> become numeric character references.</>],
        [<>An attribute set to <code>true</code></>, <>The bare attribute name, as in <code>disabled</code>.</>],
        [<><code>false</code>, <code>null</code> or <code>undefined</code></>, 'The attribute is left out.'],
        [<><code>key</code>, <code>memo</code>, <code>skip</code>, <code>ref</code> and every <code>set:</code> name</>, <>Not rendered. Event handlers, <code>set:value</code> and <code>set:innerHTML</code> leave no trace in the HTML.</>],
        ['An attribute name with whitespace, quotes, /, >, = or control characters', 'Dropped.'],
        [<>A tag name that does not match <code>{'^[A-Za-z][\\w:.-]*$'}</code></>, <>Replaced with <code>defaults.tag</code> from <code>ajo/html</code>.</>],
        [<>Void elements, such as <code>input</code>, <code>img</code> and <code>br</code></>, 'No closing tag; children are ignored.'],
        ['A plain object that was not created by JSX', <>Rendered as escaped text, such as <code>[object Object]</code>, never as an element.</>],
        [<>Children of an element with <code>skip</code></>, 'Rendered. In the browser, Ajo then leaves them as they are.'],
      ]}
    />
    <p>
      Since <code>set:</code> names are not rendered, a form field whose value must appear in the server HTML needs the
      attribute too: <code>{'<input value={title} set:value={title} />'}</code>. For a text area, render the text as its child.
      Content inserted with <code>set:innerHTML</code> is not in the server HTML either.
    </p>
    <p>
      The void elements are <code>area</code>, <code>base</code>, <code>br</code>, <code>col</code>, <code>command</code>, <code>embed</code>, <code>hr</code>, <code>img</code>, <code>input</code>, <code>keygen</code>, <code>link</code>, <code>meta</code>, <code>param</code>, <code>source</code>, <code>track</code> and <code>wbr</code>.
    </p>

    <H2 id="hydration">Take over in the browser</H2>
    <p>
      In the browser, call <code>render</code> from <code>ajo</code> on the element that holds the server HTML, with the same
      component and the same data. Ajo reconciles the existing DOM rather than replacing it:
    </p>
    <ul>
      <li>Elements with the same tag are reused, and attributes the JSX doesn’t mention are removed.</li>
      <li>Text is brought up to date with the JSX.</li>
      <li>
        Each stateful component takes over its server-rendered host and starts its generator, so setup code now runs in
        the browser and attaches its listeners.
      </li>
      <li>Keyed lists adopt the server’s list items in order; keys are not part of the HTML.</li>
      <li>Refs are called and <code>set:</code> properties, including event handlers, are assigned.</li>
    </ul>
    <Code lang="tsx" title="src/main.tsx" code={`import { render } from 'ajo'
import { Journal } from './journal'

const notes = JSON.parse(document.getElementById('notes')!.textContent!)

render(<Journal notes={notes} />, document.getElementById('root')!)`} />
    <p>
      The data has to match what the server used, so send it with the page, for example as JSON in a script element.
      Where the two trees differ, Ajo does not report a mismatch; it corrects the DOM in place, as on any other render.
      To take over only part of a container, pass the optional <code>child</code> and <code>ref</code> arguments described
      in <a href="/docs/ajo#mount">Installation</a>.
    </p>

    <H2 id="kit">With Ajo Kit</H2>
    <p>
      Ajo Kit does all of this for every route. It runs the route’s loaders on the server, renders the page and its
      layouts with <code>ajo/html</code>, writes the route data into the document, and renders the same route in the
      browser over the server HTML. <a href="/docs/kit/routing">Routing</a> and <a href="/docs/kit/loaders">Loaders</a> show
      how routes and their data are defined.
    </p>

    <Cards items={[
      ['/docs/kit/routing', 'Routing', 'Pages and layouts, rendered on the server and continued in the browser.'],
      ['/docs/ajo/lifecycle', 'Lifecycle', 'Signals and cleanup, which server rendering runs once.'],
      ['/docs/ajo/api#html', 'API reference', 'render(), html() and defaults from ajo/html.'],
    ]} />

    <Source href="https://github.com/cristianfalcone/ajo/blob/main/README.md" label="README.md in cristianfalcone/ajo" />
  </>
)
