import { Art } from '../../../components/art'
import { Cards, Code, H2, H3, Note, Source, Table } from '../../ui'

export default () => (
  <>
    <figure class="doc-figure">
      <Art name="cloves" alt="A gilded garlic bulb with three separated cloves on the sand." />
    </figure>

    <p>
      <code>ajo-cloves</code> is a catalog of ready-made cloves: plain functions that attach one behavior to a stateful
      Ajo component and return a live view of it. Controlled state, dismissal, keyboard movement, timers, media queries
      and storage each come as a separate function, so a component takes only what it needs. The catalog is also
      the behavior layer under <a href="/docs/packages/ui">ajo-ui</a>.
    </p>
    <p>
      Every clove follows the pattern described in <a href="/docs/ajo/cloves">Cloves</a>: it takes the component host,
      cleans up through <code>host.signal</code>, re-renders through <code>host.next()</code>, and returns an object whose
      identity never changes. Call cloves before the render loop; there are no call-order rules.
    </p>

    <H2 id="install">Install</H2>
    <Code lang="sh" code={`pnpm add ajo@0.1.35 ajo-cloves@0.1.2`} />
    <p>
      The package requires <code>ajo ^0.1.35</code>, has a single root entry point, and is side-effect-free, so a bundle
      keeps only the cloves you import.
    </p>

    <H2 id="compose">Compose two behaviors</H2>
    <p>
      A details button for a note shows the pattern. <code>controlled</code> lets the parent own the open state or leave
      it to the component; <code>dismiss</code> closes the panel on Escape or on a pointer press outside it. Neither
      knows anything about the markup.
    </p>
    <Code lang="tsx" title="src/notes/details.tsx" code={`import type { Stateful } from 'ajo'
import { controlled, dismiss } from 'ajo-cloves'

type Args = {
  label: string
  open?: boolean
  onOpenChange?: (open: boolean, event?: Event) => void
}

const Details: Stateful<Args> = function* (args) {

  let trigger: HTMLButtonElement | null = null
  let panel: HTMLDivElement | null = null

  const open = controlled(this, {
    fallback: false,
    onChange: (value, event) => args.onOpenChange?.(value, event),
  })

  dismiss(this, {
    active: () => open.value,
    inside: () => [trigger, panel],
    outside: true,
    onDismiss: event => open.set(false, event),
  })

  for (args of this) {
    open.sync(args.open) // undefined leaves the component in charge

    yield (
      <>
        <button
          type="button"
          ref={el => trigger = el}
          aria-expanded={open.value ? 'true' : 'false'}
          set:onclick={event => open.set(!open.value, event)}
        >
          {args.label}
        </button>
        {open.value && <div ref={el => panel = el}>Created on Tuesday · 3 revisions</div>}
      </>
    )
  }
}

export default Details`} />
    <p>
      Options that are functions, such as <code>active</code> and <code>inside</code>, are read when the behavior runs,
      so they always see the latest state and arguments. Reassigning <code>args</code> in <code>for (args of this)</code>{' '}
      keeps the <code>onChange</code> closure current too.
    </p>

    <H2 id="catalog">Catalog</H2>
    <p>
      Every clove takes the host first and, when it has options, one options object. The tables list each export as the
      published type declarations define it.
    </p>

    <H3 id="interaction">Interaction</H3>
    <Table
      head={['Export', 'Purpose', 'Options and view']}
      rows={[
        [<code>controlled</code>, 'Controlled or uncontrolled value state.', <>Options <code>fallback</code>, <code>onChange</code>. View <code>value</code>, <code>controlled</code>, <code>sync(arg)</code>, <code>set</code> (notifies <code>onChange</code> before the value updates), <code>init</code> (seeds an uncontrolled value without notifying). <code>sync(undefined)</code> means uncontrolled; any other value, <code>null</code> included, binds.</>],
        [<code>dismiss</code>, 'Escape anywhere in the host’s document, unless a handler already prevented it, and optional outside-pointer dismissal.', <><code>active</code>, <code>inside</code>, <code>escape</code> (boolean, default true), <code>outside</code> (default false), <code>prevent</code>, <code>onDismiss</code>.</>],
        [<code>hover</code>, 'Hover intent across named zones with open and close delays.', <>Required <code>openDelay</code>, <code>closeDelay</code> (ms) and <code>onChange</code>. View <code>hold</code>, <code>release</code>, <code>sync</code>, <code>cancel</code>.</>],
        [<code>timer</code>, 'One-shot timeout cleared with the host.', <>No options. View <code>start(ms, fn)</code>, which replaces a pending task, <code>stop</code>, <code>running</code>.</>],
        [<code>roving</code>, 'Arrow, Home and End movement over a live item list; without a current item, arrows start at the first or last item.', <><code>items</code>, <code>orientation</code> (<code>horizontal</code> or <code>vertical</code>), <code>dir</code>, <code>loop</code>, <code>current</code>, <code>onMove</code>. View <code>handle(event)</code>.</>],
        [<code>typeahead</code>, <>Printable-key buffer matched against <code>data-label</code> or text content; resets after 600 ms.</>, <><code>items</code>, <code>onMatch</code>. View <code>handle(event)</code>.</>],
        [<code>selection</code>, 'Single or multiple selection of string values.', <><code>multiple</code>, <code>required</code>, <code>fallback</code>, <code>onChange</code>. View <code>has</code>, <code>toggle</code>, <code>sync</code>.</>],
        [<code>move</code>, 'Pointer-drag sessions with deltas and cancellation.', <><code>onStart</code>, <code>onMove</code>, <code>onEnd</code> receive <code>dx</code>, <code>dy</code>, <code>canceled</code>. View <code>start(event)</code>.</>],
        [<code>hotkey</code>, 'A global single-chord keyboard shortcut; a match is always prevented.', <><code>keys</code>, <code>active</code>, <code>onPress</code>.</>],
        [<code>announce</code>, <>Polite screen-reader announcements through one <code>role=status</code> region that lives with the document.</>, <>No options. View <code>polite(message)</code>.</>],
      ]}
    />

    <H3 id="positioning">Positioning</H3>
    <Table
      head={['Export', 'Purpose', 'Options and view']}
      rows={[
        [<code>indicator</code>, <>Writes a marked child’s box to its container as <code>--indicator-x</code>, <code>-y</code>, <code>-w</code> and <code>-h</code>, with <code>data-indicator="true"</code> while a mark exists.</>, <><code>target</code>, <code>of</code>. View <code>sync</code>.</>],
      ]}
    />
    <p>
      A theme draws a pseudo-element from those variables and transitions it, so an active marker glides between tabs
      instead of jumping. This site’s documentation sidebar uses it for the current page.
    </p>

    <H3 id="sensors">Sensors</H3>
    <Table
      head={['Export', 'Purpose', 'Options and view']}
      rows={[
        [<code>media</code>, <>A media-query match, subscribed at setup. Dark mode is <code>(prefers-color-scheme: dark)</code>.</>, <><code>query</code>. View <code>matches</code>, <code>sync</code> (needed only when the query changes).</>],
        [<code>storage</code>, <>A <code>localStorage</code> string that follows other tabs. Compare its value with known literals.</>, <><code>key</code> (a string), <code>fallback</code>. View <code>value</code>, <code>set</code>.</>],
        [<code>scrolling</code>, 'Frame-coalesced scroll tracking for a live element.', <><code>target</code>, <code>onScroll</code>, <code>onEnd</code>. View <code>sync</code>.</>],
        [<code>resize</code>, <>Shared <code>ResizeObserver</code> notifications for a live element.</>, <><code>target</code>, <code>onResize</code>. View <code>sync</code>.</>],
        [<code>overflow</code>, <>Stamps <code>data-overflow-x</code> and <code>data-overflow-y</code> (<code>start</code>, <code>end</code> or <code>both</code>) while content overflows.</>, <><code>target</code>. View <code>sync</code>.</>],
        [<code>visibility</code>, 'Document visibility.', <>No options. View <code>visible</code>.</>],
      ]}
    />
    <p>
      Cloves with a <code>target</code> option observe an element you hold in a ref. Call <code>sync()</code> in the
      render loop, after the ref may have changed, and the clove moves its listeners to the new element.
    </p>

    <H3 id="infrastructure">Infrastructure</H3>
    <Table
      head={['Export', 'Purpose']}
      rows={[
        [<code>browser()</code>, <>True when both <code>window</code> and <code>document</code> exist.</>],
        [<code>dom(value)</code>, <>True for a real element, false for an <code>ajo/html</code> protocol-only host.</>],
        [<code>listen(host, type, handler, opts?)</code>, 'Adds a host listener that stops with the host or an optional caller signal; inert under SSR.'],
        [<><code>callHandler</code>, <code>callRef</code></>, 'Call a consumer’s optional event handler or callback ref.'],
        [<code>clamp(value, min, max)</code>, 'Clamps a number to an inclusive range.'],
        [<code>remember(cache, key, value)</code>, 'Stores a value in an insertion-ordered map of at most 32 keys.'],
        [<code>id(prefix)</code>, 'A monotonic id per prefix.'],
        [<code>frame(fn)</code>, <>Coalesces calls into one run on the next animation frame; the scheduler has <code>cancel()</code>.</>],
      ]}
    />

    <H2 id="attr-bags">Attr bags</H2>
    <p>
      When a behavior needs several attributes and handlers on one rendered element, its view exposes an attr bag to
      spread in JSX. A bag holds HTML attributes such as <code>id</code>, <code>role</code>, <code>tabindex</code>,{' '}
      <code>aria-*</code> and <code>data-*</code>, plus Ajo <code>set:on*</code> handlers. <code>ajo/html</code> renders the
      attributes on the server and the client attaches the handlers during hydration. Ajo reapplies a bag when keyed
      reconciliation reuses an element.
    </p>
    <p>
      <a href="/docs/packages/ui">ajo-ui</a>’s <code>Field</code> works this way: its context carries <code>controlAttrs</code>,{' '}
      <code>buttonAttrs</code> and <code>groupAttrs</code>, and a custom control inside a <code>Field</code> spreads one
      of them to get its <code>id</code>, <code>aria-describedby</code> and, when invalid, <code>aria-invalid</code> and{' '}
      <code>aria-errormessage</code>.
    </p>
    <Code lang="tsx" title="src/notes/title-field.tsx" code={`import { Field, FieldContext, FieldError, FieldLabel } from 'ajo-ui/field'

const TitleInput = () => <input name="title" {...FieldContext()?.controlAttrs} />

export default ({ error }: { error?: string }) => (
  <Field name="title" invalid={Boolean(error)}>
    <FieldLabel>Title</FieldLabel>
    <TitleInput />
    <FieldError>{error}</FieldError>
  </Field>
)`} />

    <H2 id="runtime">Runtime behavior</H2>
    <ul>
      <li>
        Work attached to a host stops when <code>host.signal</code> aborts: on unmount, and on a reset that restarts the
        generator, after which the cloves set up again. APIs that accept a caller signal stop when either signal aborts.
      </li>
      <li>
        State changes run inside <code>host.next()</code>, so they re-render the component and are ignored after it ends.
        Views such as <code>timer</code> and <code>storage</code> also become inert once their host has ended.
      </li>
      <li>
        Sensors subscribe per host: each view adds its own listener and removes it when its host ends.
      </li>
      <li>
        DOM behavior follows native browser behavior and accessible interaction patterns. Cloves compute movement and
        state; your component decides where focus goes and what renders.
      </li>
    </ul>
    <Note kind="note" title="During server rendering">
      <p>
        Under <code>ajo/html</code> the host has no DOM, and every clove returns a view of the same shape without touching
        the document. <code>media().matches</code> is <code>false</code>, <code>storage().value</code> is its{' '}
        <code>fallback</code>, and <code>visibility().visible</code> is <code>true</code>. Listeners from{' '}
        <code>dismiss</code>, <code>hotkey</code> and <code>listen</code> are not attached. Components can call cloves
        unconditionally and render the fallback state on the server.
      </p>
    </Note>

    <H2 id="examples">More examples</H2>

    <H3 id="theme">A theme toggle</H3>
    <p>
      <code>media</code> follows the system preference and <code>storage</code> remembers an explicit choice, in every
      open tab. The component writes to the document only in a browser.
    </p>
    <Code lang="tsx" title="src/theme-toggle.tsx" code={`import type { Stateful } from 'ajo'
import { browser, media, storage } from 'ajo-cloves'

const ThemeToggle: Stateful = function* () {

  const system = media(this, { query: () => '(prefers-color-scheme: dark)' })
  const saved = storage(this, { key: 'theme', fallback: 'system' })

  while (true) {
    const dark = saved.value === 'dark' || (saved.value !== 'light' && system.matches)

    if (browser()) document.documentElement.dataset.theme = dark ? 'dark' : 'light'

    yield (
      <button
        type="button"
        aria-pressed={dark ? 'true' : 'false'}
        set:onclick={() => saved.set(dark ? 'light' : 'dark')}
      >
        Dark theme
      </button>
    )
  }
}

export default ThemeToggle`} />

    <H3 id="shortcut">A keyboard shortcut</H3>
    <p>
      <code>hotkey</code> listens on the window for one chord: modifiers <code>mod</code>, <code>ctrl</code>,{' '}
      <code>meta</code>, <code>alt</code> and <code>shift</code> joined with <code>+</code> to one key. <code>mod</code>{' '}
      matches Ctrl or Meta, but not both at once. A match always calls <code>preventDefault()</code>, and{' '}
      <code>active</code> can switch the shortcut off.
    </p>
    <Code lang="tsx" title="src/notes/quick-note.tsx" code={`import type { Stateful } from 'ajo'
import { hotkey } from 'ajo-cloves'

const QuickNote: Stateful = function* () {

  let input: HTMLInputElement | null = null

  hotkey(this, { keys: () => 'mod+k', onPress: () => input?.focus() })

  while (true) yield (
    <>
      <label for="quick-note">New note</label>
      <input id="quick-note" name="text" ref={el => input = el} />
    </>
  )
}

export default QuickNote`} />

    <Cards items={[
      ['/docs/ajo/cloves', 'Cloves', 'The pattern: write your own clove in a few lines.'],
      ['/docs/packages/ui', 'Unstyled UI', 'Component families built on these behaviors.'],
      ['/docs/ajo/lifecycle', 'Lifecycle', 'How this.signal and this.next() drive cleanup and updates.'],
    ]} />
    <Source href="https://github.com/cristianfalcone/ajo-kit/blob/main/packages/ajo-cloves/README.md" />
  </>
)
