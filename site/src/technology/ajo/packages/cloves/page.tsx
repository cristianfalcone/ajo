import { Art } from '../../../../components/art'
import { Cards, Code, H2, H3, Note, Source } from '../../../../docs/ui'

export default () => (
  <>
    <figure class="doc-figure">
      <Art name="cloves" alt="A gilded garlic bulb with three separated cloves on the sand." />
    </figure>

    <p>
      <code>ajo-cloves</code> is Ajo’s toolbox of ready-made UI behaviors: controlled state, click-outside dismissal,
      keyboard shortcuts, roving focus, media queries, synced <code>localStorage</code>, and more. Every clove is a
      tiny, tree-shakeable function that attaches to a stateful component’s <code>this</code> and cleans itself up
      automatically via <code>host.signal</code>.
    </p>
    <p>
      This is the exact behavior layer powering <a href="/technology/ajo/packages/ui">ajo-ui</a>, and it follows all six{' '}
      <a href="/technology/ajo/cloves">clove rules</a> with zero hook call-order restrictions.
    </p>

    <H2 id="install">Install</H2>
    <Code lang="sh" code={`pnpm add ajo@0.2.1 ajo-cloves@0.2.1`} />
    <p>
      One root import, side-effect-free, requires <code>ajo ^0.2.0</code>. Your bundle keeps only the functions you
      import.
    </p>

    <H2 id="compose">See two cloves work together</H2>
    <p>
      Here is a disclosure panel built in 30 lines: <code>controlled</code> lets a parent optionally own the open
      state, and <code>dismiss</code> closes the panel on Escape or an outside click. Neither touches your markup or
      styling:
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
    open.sync(args.open) // undefined lets the component own its state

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
      Notice how options like <code>active</code> and <code>inside</code> are getters: they always read the latest
      state and refs without stale closures.
    </p>

    <H2 id="catalog">What is in the box</H2>
    <p>The catalog splits into four practical groups (the linked README lists every signature and option):</p>
    <ul>
      <li>
        <strong>Interaction:</strong> controlled state, dismissal, hover intent, timers, roving focus, typeahead,
        selection, pointer drags, keyboard shortcuts, and screen-reader announcements.
      </li>
      <li>
        <strong>Positioning:</strong> <code>indicator</code> measures the active child and writes{' '}
        <code>--indicator-*</code> CSS variables so active highlights glide smoothly (used by this site’s docs sidebar).
      </li>
      <li>
        <strong>Sensors:</strong> media queries, cross-tab <code>localStorage</code>, scroll, resize, overflow, and tab
        visibility.
      </li>
      <li>
        <strong>Authoring helpers:</strong> <code>browser()</code>, <code>listen()</code>, and <code>frame()</code>{' '}
        for writing your own cloves cleanly.
      </li>
    </ul>
    <p>
      For cloves that watch a ref via <code>target</code>, call <code>sync()</code> inside your render loop whenever
      the element might change so listeners follow the new node.
    </p>

    <H2 id="examples">Two everyday recipes</H2>

    <H3 id="theme">Cross-tab theme toggle</H3>
    <p>
      Combine <code>media</code> (system preference) and <code>storage</code> (persisted across open tabs):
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

    <H3 id="shortcut">Command palette shortcut (Cmd/Ctrl+K)</H3>
    <p>
      <code>hotkey</code> matches chords joined with <code>+</code> (<code>mod</code> matches Ctrl on Linux/Windows and
      Meta on macOS), calls <code>preventDefault()</code> on match, and can be paused with <code>active</code>:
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

    <H2 id="attr-bags">Spreading attr bags</H2>
    <p>
      Some behaviors bundle ARIA attributes and <code>set:on*</code> handlers into an <strong>attr bag</strong> you
      spread directly onto an element (for example, <code>FieldContext()?.controlAttrs</code> in{' '}
      <a href="/technology/ajo/packages/ui">ajo-ui</a> wires <code>id</code>, <code>aria-describedby</code>, and{' '}
      <code>aria-invalid</code> automatically):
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

    <H2 id="runtime">Lifecycle and server rendering</H2>
    <ul>
      <li><strong>Automatic cleanup:</strong> every listener, timer, and sensor stops when <code>host.signal</code> aborts on unmount or component reset.</li>
      <li><strong>Safe updates:</strong> mutations flow through <code>host.next()</code> and become harmless no-ops after unmount.</li>
    </ul>
    <Note title="Safe to call unconditionally during SSR">
      <p>
        Under <code>ajo/html</code>, every clove returns its fallback shape without touching the DOM
        (<code>media().matches</code> is <code>false</code>, <code>storage().value</code> is its <code>fallback</code>,{' '}
        <code>visibility().visible</code> is <code>true</code>) and attaches zero listeners.
      </p>
    </Note>

    <Cards items={[
      ['/technology/ajo/cloves', 'Write your own clove', 'The six rules behind every clove in this catalog.'],
      ['/technology/ajo/packages/ui', 'Unstyled UI', 'Accessible component families built on ajo-cloves.'],
      ['/technology/ajo/lifecycle', 'Lifecycle', 'How this.signal and this.next() power teardown and updates.'],
    ]} />
    <Source href="https://github.com/cristianfalcone/ajo/blob/main/packages/ajo-cloves/README.md" />
  </>
)
