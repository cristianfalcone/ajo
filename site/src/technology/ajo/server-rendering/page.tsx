import { Cards, Code, H2, Note, Source, Table } from '../../../docs/ui'

export default () => (
  <>
    <p>
      Your Ajo components do not need a separate server template language. Call <code>render()</code> from{' '}
      <code>ajo/html</code> on the server to produce clean HTML right away, then let <code>render()</code> from{' '}
      <code>ajo</code> adopt that existing DOM in the browser instead of rebuilding it from scratch.
    </p>

    <H2 id="render">Render components to an HTML string</H2>
    <p>
      Server rendering is synchronous and never waits for promises: fetch your data first, pass it in as args, and
      render to a string.
    </p>
    <Code lang="tsx" title="server/journal.tsx" code={`import { render as toHTML } from 'ajo/html'
import { Journal } from '../src/journal'

const notes = await loadNotes()                // load your data first
const html = toHTML(<Journal notes={notes} />) // ready to send in your HTTP response`} />

    <H2 id="stateful">How stateful components run on the server</H2>
    <p>During server rendering, every stateful component executes once from top to first <code>yield</code>:</p>
    <ol>
      <li>Setup code runs, followed by the render loop up to its first <code>yield</code>.</li>
      <li>Ajo renders the yielded tree inside the host tag (applying <code>.is</code>, <code>.attrs</code>, and <code>attr:</code> values).</li>
      <li>The generator immediately closes via <code>return()</code>, running <code>finally</code> blocks and aborting <code>this.signal</code>.</li>
    </ol>
    <p>
      Because there is no DOM on the server, <code>this</code> only implements the host protocol (iteration for args,{' '}
      <code>signal</code>, and context). <code>next()</code> and <code>return()</code> are no-ops,{' '}
      <code>throw()</code> rethrows immediately, refs are skipped, and event handlers are omitted. Error boundaries
      work identically: if children throw, your <code>catch</code> fallback renders instead.
    </p>
    <Note kind="caution" title="Load data before rendering on the server">
      <p>
        Any <code>fetch</code> kicked off in setup with <code>this.signal</code> aborts the instant the HTML string is
        produced. Fetch server-rendered data ahead of time and pass it in as args.
      </p>
    </Note>

    <H2 id="guards">Guard browser-only APIs</H2>
    <p>
      Setup code before the loop runs on both server and client. Wrap DOM listeners, timers, observers, and{' '}
      <code>localStorage</code> behind <code>{"typeof document != 'undefined' && this.nodeType == 1"}</code> so server
      renders stay clean:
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
      On the server this renders an empty textarea; once the browser takes over, it restores the saved draft. The{' '}
      <a href="/technology/ajo/cloves#rules">clove rules</a> follow the exact same guard.
    </p>

    <H2 id="output">What the HTML output looks like</H2>
    <p><code>ajo/html</code> escapes data safely by default and leaves browser-only props out of the markup:</p>
    <Table
      head={['Input', 'HTML output']}
      rows={[
        ['Text and attribute values', <>Escaped automatically (<code>{'& < > " \''}</code> become character references).</>],
        [<>Boolean <code>true</code> attribute</>, <>Bare attribute name, such as <code>disabled</code>.</>],
        [<><code>false</code>, <code>null</code>, or <code>undefined</code></>, 'Attribute omitted.'],
        [<><code>key</code>, <code>memo</code>, <code>skip</code>, <code>ref</code>, and all <code>set:*</code></>, 'Omitted from HTML (events, set:value, and set:innerHTML never leak into markup).'],
        ['Unsafe attribute names (spaces, quotes, /, >, =, control chars)', 'Dropped.'],
        [<>Invalid tag names (outside <code>{'^[A-Za-z][\\w:.-]*$'}</code>)</>, <>Safely rendered as <code>div</code>.</>],
        ['Void elements (input, img, br, meta, link, hr, etc.)', 'No closing tag; children ignored.'],
        ['Plain non-JSX objects (e.g. parsed JSON)', 'Rendered as escaped text, never interpreted as elements.'],
        [<>Children inside <code>skip</code></>, 'Included in server HTML, then left untouched in the browser.'],
      ]}
    />
    <Note kind="tip" title="Pre-filling inputs in SSR">
      <p>
        Because <code>set:value</code> is skipped in HTML output, pass both attributes when an input should render
        pre-filled before JavaScript loads: <code>{'<input value={title} set:value={title} />'}</code>. For a{' '}
        <code>{'<textarea>'}</code>, render the text as its child.
      </p>
    </Note>
    <p>
      Full void element list: <code>area</code>, <code>base</code>, <code>br</code>, <code>col</code>,{' '}
      <code>embed</code>, <code>hr</code>, <code>img</code>, <code>input</code>, <code>keygen</code>,{' '}
      <code>link</code>, <code>meta</code>, <code>param</code>, <code>source</code>, <code>track</code>, and{' '}
      <code>wbr</code>.
    </p>

    <H2 id="hydration">Resuming in the browser</H2>
    <p>
      Embed the same initial data in your page and call <code>render()</code> from <code>ajo</code> on the container.
      Ajo adopts the existing DOM nodes in place, starts stateful generators, attaches <code>set:</code> handlers, and
      fires refs:
    </p>
    <Code lang="tsx" title="src/main.tsx" code={`import { render } from 'ajo'
import { Journal } from './journal'

const notes = JSON.parse(document.getElementById('notes')!.textContent!)

render(<Journal notes={notes} />, document.getElementById('root')!)`} />
    <p>
      There are no scary hydration-mismatch crashes: if a node differs slightly, Ajo simply patches it in place. To
      hydrate only a slice of a server-rendered container, use the optional range arguments shown in{' '}
      <a href="/technology/ajo#mount">Meet Ajo &amp; install</a>.
    </p>

    <H2 id="kit">Automatic with Ajo Kit</H2>
    <p>
      If you use Ajo Kit, all of this happens automatically on every route: Kit runs your loaders, renders HTML on the
      server, embeds the JSON payload, and resumes in the browser without refetching. See{' '}
      <a href="/technology/kit/routing">Routing</a> and <a href="/technology/kit/loaders">Loaders</a>.
    </p>

    <Cards items={[
      ['/technology/kit/routing', 'Routing', 'Automatic SSR and client handoff for every route in Kit.'],
      ['/technology/ajo/lifecycle', 'Lifecycle', 'How signals and finally blocks run on server and client.'],
      ['/technology/ajo/api#html', 'API reference', 'Exact render() signatures for ajo and ajo/html.'],
    ]} />

    <Source href="https://github.com/cristianfalcone/ajo/blob/main/packages/ajo/README.md" />
  </>
)
