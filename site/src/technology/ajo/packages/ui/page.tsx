import { Cards, Code, H2, Note, Source } from '../../../../docs/ui'

export default () => (
  <>
    <p>
      <code>ajo-ui</code> gives you accessible, keyboard-ready UI primitives (dialogs, tabs, popovers, command palettes,
      selects, data tables, and more) with <strong>zero baked-in visual styles</strong>. It handles semantics, ARIA
      wiring, focus, and state using <a href="/technology/ajo/packages/cloves">ajo-cloves</a> while leaving every pixel to your
      own CSS or a ready-made theme like <a href="/technology/ajo/packages/playa">Playa</a>.
    </p>
    <p>
      Whenever the browser already has a native primitive, <code>ajo-ui</code> builds on it: real{' '}
      <code>&lt;dialog&gt;</code> modals, the Popover API, <code>&lt;details&gt;</code>, and native form controls.
    </p>

    <H2 id="install">Install</H2>
    <Code lang="sh" code={`pnpm add ajo@0.2.1 ajo-ui@0.3.0`} />
    <p>
      Requires <code>ajo ^0.2.0</code>. Import each family from its own tree-shakeable subpath (there is no root entry):
    </p>
    <Code lang="tsx" code={`import { Popover, PopoverContent, PopoverTrigger } from 'ajo-ui/popover'
import { Tabs, TabsContent, TabsList, TabsTrigger } from 'ajo-ui/tabs'`} />
    <p>
      Positioned overlays bundle <code>@floating-ui/dom</code> internally and accept <code>placement</code> (such as{' '}
      <code>bottom-start</code> or <code>auto</code>) and <code>gap</code> in pixels.
    </p>

    <H2 id="tabs">Example 1: Accessible tabs</H2>
    <Code lang="tsx" title="src/notes/editor.tsx" code={`import { Tabs, TabsContent, TabsList, TabsTrigger } from 'ajo-ui/tabs'

export default () => (
  <Tabs defaultValue="write" class="editor-tabs">
    <TabsList aria-label="Note">
      <TabsTrigger value="write">Write</TabsTrigger>
      <TabsTrigger value="preview">Preview</TabsTrigger>
    </TabsList>
    <TabsContent value="write">
      <textarea name="text" aria-label="Note text" />
    </TabsContent>
    <TabsContent value="preview">Nothing to preview yet.</TabsContent>
  </Tabs>
)`} />
    <p>
      Out of the box you get <code>role="tablist"</code>, <code>role="tab"</code>, <code>aria-selected</code>,{' '}
      <code>aria-controls</code>, roving arrow/Home/End focus (<code>loop={'{false}'}</code> disables wrap),{' '}
      <code>activationMode</code> (<code>automatic</code> or <code>manual</code>), <code>orientation</code>,{' '}
      <code>forceMount</code>, plus <code>--indicator-*</code> CSS variables and overflow attributes for styling a
      gliding underline.
    </p>

    <H2 id="dialog">Example 2: Native modal dialog</H2>
    <Code lang="tsx" title="src/notes/delete-note.tsx" code={`import {
  Dialog, DialogClose, DialogContent, DialogDescription,
  DialogFooter, DialogHeader, DialogTitle, DialogTrigger,
} from 'ajo-ui/dialog'

export default ({ onDelete }: { onDelete: () => void }) => (
  <Dialog>
    <DialogTrigger class="button">Delete note</DialogTrigger>
    <DialogContent class="dialog">
      <DialogHeader>
        <DialogTitle>Delete this note?</DialogTitle>
        <DialogDescription>It disappears from every open tab. This cannot be undone.</DialogDescription>
      </DialogHeader>
      <DialogFooter>
        <DialogClose class="button">Keep it</DialogClose>
        <DialogClose class="button danger" set:onclick={onDelete}>Delete</DialogClose>
      </DialogFooter>
    </DialogContent>
  </Dialog>
)`} />
    <p>
      <code>DialogContent</code> opens a native <code>&lt;dialog&gt;</code> with <code>showModal()</code> (or{' '}
      <code>show()</code> when <code>modal={'{false}'}</code>), wires <code>DialogTitle</code> and{' '}
      <code>DialogDescription</code>, closes on Escape or backdrop click (preventable via <code>preventDefault()</code>{' '}
      in <code>set:onkeydown</code> or <code>onPointerDownOutside</code>), and returns focus to the trigger when closed.
    </p>

    <H2 id="families">Component families and Field wiring</H2>
    <p>
      The library spans foundations (<code>field</code>, <code>direction</code>), disclosure, menus, form inputs,
      overlays, feedback, and data display up through <code>data-table</code> and <code>virtual-list</code> (every
      subpath is listed in the package README).
    </p>
    <p>
      <code>Field</code> automatically connects <code>FieldLabel</code>, <code>FieldDescription</code>, and{' '}
      <code>FieldError</code> to built-in controls (Checkbox, Switch, Slider, InputOTP, Select, InputDate, CheckboxGroup,
      RadioGroup). For custom inputs, spread <code>controlAttrs</code>, <code>buttonAttrs</code>, or{' '}
      <code>groupAttrs</code> from <code>FieldContext()</code>.
    </p>

    <H2 id="styling">Styling with data-slot and state attributes</H2>
    <p>
      Every part renders a predictable <code>data-slot</code> (such as <code>tabs-trigger</code> or{' '}
      <code>dialog-content</code>) and accepts <code>class</code> directly (composite families like Calendar, InputDate,
      and DataTable also take a <code>classNames</code> map):
    </p>
    <Code lang="css" title="src/styles/editor.css" code={`[data-slot="tabs-list"] { display: flex; gap: 0.25rem; }
[data-slot="tabs-trigger"][data-state="active"] { border-bottom: 2px solid currentColor; }

[data-slot="dialog-content"] { max-width: 28rem; padding: 1.5rem; border-radius: 12px; }
[data-slot="dialog-content"]::backdrop { background: rgb(0 0 0 / 0.5); }

[data-slot="command-item"][data-highlighted="true"] { background: var(--highlight); }`} />
    <p>
      Boolean states render <code>data-x="true"</code> when active and disappear when inactive. Named states appear in{' '}
      <code>data-state</code> (like <code>open</code> / <code>closed</code> or <code>active</code> /{' '}
      <code>inactive</code>). Beyond the README defaults, Checkbox also renders <code>indeterminate</code>, Input OTP{' '}
      <code>complete</code> or <code>incomplete</code>, Progress <code>loading</code>, <code>complete</code> or{' '}
      <code>indeterminate</code>, Calendar day buttons <code>selected</code> or <code>unselected</code>, and desktop
      Sidebar <code>expanded</code> or <code>collapsed</code>.
    </p>

    <H2 id="state">Controlled vs uncontrolled state</H2>
    <p>
      Every stateful family uses the same trio: <code>value</code> / <code>defaultValue</code> /{' '}
      <code>onValueChange</code> (or <code>open</code>, <code>checked</code>, <code>pressed</code>). Omit the controlled
      prop to let the component manage itself, or pass a value (including <code>null</code> or <code>[]</code> when
      empty) to drive it from your generator:
    </p>
    <Code lang="tsx" code={`const Search: Stateful = function* () {

  let open = false

  const change = (next: boolean) => this.next(() => open = next)

  while (true) yield (
    <Dialog open={open} onOpenChange={change}>
      …
    </Dialog>
  )
}`} />

    <H2 id="localization">Localization, RTL, and utilities</H2>
    <p>
      Every screen-reader or visible label can be overridden via props (like <code>resultsLabel</code> or{' '}
      <code>nextMonthLabel</code>). Date components read a BCP 47 <code>locale</code> (falling back to{' '}
      <code>&lt;html lang&gt;</code> and then <code>en-US</code> so SSR and browser always match). Wrap subtrees in{' '}
      <code>DirectionProvider</code> from <code>ajo-ui/direction</code> for RTL, and use <code>part</code> and{' '}
      <code>clx</code> from <code>ajo-ui/utils</code> when building your own themed components:
    </p>
    <Code lang="tsx" code={`import { DirectionProvider } from 'ajo-ui/direction'

<DirectionProvider dir="rtl">
  <App />
</DirectionProvider>`} />

    <Note title="Used right here on ajo.dev">
      <p>
        This site’s search bar (Dialog + Command) and landing page code tabs (Tabs) are real <code>ajo-ui</code>{' '}
        components styled strictly through <code>data-slot</code> hooks.
      </p>
    </Note>

    <Cards items={[
      ['/technology/ajo/packages/playa', 'Playa', 'Want it styled already? Use Playa on top of ajo-ui.'],
      ['/technology/ajo/packages/cloves', 'Cloves catalog', 'The reusable behaviors powering every family here.'],
      ['/technology/ajo/components', 'Components', 'Stateless functions and stateful generators in Ajo.'],
    ]} />
    <Source href="https://github.com/cristianfalcone/ajo/blob/main/packages/ajo-ui/README.md" />
  </>
)
