import { Cards, Code, H2, Note, Source, Table } from '../../ui'

export default () => (
  <>
    <p>
      <code>ajo-ui</code> is a set of accessible component families for Ajo with no visual design of its own. Each family
      renders semantic elements, wires the ARIA relationships between its parts, handles the keyboard, and manages
      controlled or uncontrolled state. What it leaves to you is every pixel: you style its stable{' '}
      <code>data-slot</code> and state attributes with your own CSS, or use a theme such as{' '}
      <a href="/docs/packages/playa">Playa</a> that is built on top of it.
    </p>
    <p>
      The families prefer native semantics before emulating them: a <code>&lt;dialog&gt;</code> element for modal
      conversations, the Popover API for non-modal floating surfaces, <code>&lt;details&gt;</code> for disclosure, native
      inputs for form ownership, and real buttons and links for activation and navigation. Their shared behaviors come from{' '}
      <a href="/docs/packages/cloves">ajo-cloves</a>.
    </p>

    <H2 id="install">Install</H2>
    <Code lang="sh" code={`pnpm add ajo@0.1.35 ajo-ui@0.1.2`} />
    <p>
      <code>ajo-ui</code> requires <code>ajo ^0.1.35</code>. It ships compiled ES modules and <code>.d.ts</code>{' '}
      declarations for every family and <code>ajo-ui/utils</code>. Positioned families use{' '}
      <code>@floating-ui/dom</code> internally, pinned as a regular dependency; applications do not import it.
    </p>

    <H2 id="imports">Imports</H2>
    <p>Import each family from its own subpath; the package has no root entry:</p>
    <Code lang="tsx" code={`import { Popover, PopoverContent, PopoverTrigger } from 'ajo-ui/popover'
import { Tabs, TabsContent, TabsList, TabsTrigger } from 'ajo-ui/tabs'`} />
    <p>
      Family subpaths are side-effect-free and tree-shakeable. Helpers for building your own components live at{' '}
      <code>ajo-ui/utils</code>.
    </p>

    <H2 id="families">Families</H2>
    <Table
      head={['Group', 'Family subpaths']}
      rows={[
        ['Foundations', <><code>direction</code>, <code>field</code>, <code>input-group</code></>],
        ['Disclosure and layout', <><code>accordion</code>, <code>collapsible</code>, <code>dialog</code>, <code>drawer</code>, <code>resizable</code>, <code>sidebar</code></>],
        ['Navigation and menus', <><code>command</code>, <code>context-menu</code>, <code>menu</code>, <code>menubar</code>, <code>navigation-menu</code>, <code>tabs</code>, <code>toolbar</code></>],
        ['Inputs and selection', <><code>calendar</code>, <code>checkbox</code>, <code>checkbox-group</code>, <code>input-date</code>, <code>input-otp</code>, <code>radio-group</code>, <code>select</code>, <code>slider</code>, <code>switch</code>, <code>toggle</code>, <code>toggle-group</code></>],
        ['Overlays and feedback', <><code>popover</code>, <code>progress</code>, <code>toast</code>, <code>tooltip</code></>],
        ['Data and display', <><code>avatar</code>, <code>carousel</code>, <code>chart</code>, <code>data-table</code>, <code>message-scroller</code>, <code>virtual-list</code></>],
      ]}
    />
    <p>
      A family exports its root and parts under one name, such as <code>Tabs</code>, <code>TabsList</code>,{' '}
      <code>TabsTrigger</code> and <code>TabsContent</code>, together with their argument types. Positioned families take
      two positioning arguments: <code>placement</code> (<code>top</code>, <code>right</code>, <code>bottom</code> or{' '}
      <code>left</code>, optionally with <code>-start</code> or <code>-end</code>, or <code>auto</code>) and{' '}
      <code>gap</code> in CSS pixels, typed as <code>PopupPlacement</code> and <code>PopupPosition</code> by those
      families’ subpaths.
    </p>
    <p>
      <code>Field</code> connects one label, description and error message to the control composed inside it through{' '}
      <code>FieldLabel</code>, <code>FieldDescription</code> and <code>FieldError</code>. Checkbox, Switch, Slider,
      InputOTP, the input group, Select and the InputDate family take the field’s id and ARIA wiring themselves, and
      CheckboxGroup and RadioGroup become the labelled group. A custom control spreads <code>controlAttrs</code>,{' '}
      <code>buttonAttrs</code> or <code>groupAttrs</code> from <code>FieldContext()</code>.
    </p>

    <H2 id="tabs">Tabs</H2>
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
      The list gets <code>role="tablist"</code>, each trigger is a <code>button</code> with <code>role="tab"</code>,{' '}
      <code>aria-selected</code> and <code>aria-controls</code>, and each panel is a <code>tabpanel</code> labelled by its
      trigger. Only the selected trigger is in the tab order; arrow keys, Home and End move between triggers and wrap at
      the ends unless <code>loop={'{false}'}</code>.
    </p>
    <ul>
      <li>
        <code>activationMode</code> is <code>automatic</code> by default, selecting a tab as focus reaches it;{' '}
        <code>manual</code> waits for Enter, Space or a click.
      </li>
      <li><code>orientation</code> is <code>horizontal</code> or <code>vertical</code>, and <code>dir</code> sets the arrow direction.</li>
      <li>Inactive panels are not rendered unless <code>forceMount</code> keeps them mounted and hidden.</li>
      <li>
        The list carries <code>--indicator-*</code> variables for a sliding marker and <code>data-overflow-x</code> or{' '}
        <code>data-overflow-y</code> while its triggers overflow.
      </li>
    </ul>

    <H2 id="dialog">Dialog</H2>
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
      <code>DialogContent</code> renders a native <code>&lt;dialog&gt;</code> opened with <code>showModal()</code>, or
      with <code>show()</code> when <code>modal={'{false}'}</code>. It is labelled by <code>DialogTitle</code> and
      described by <code>DialogDescription</code>. Escape and a click on the backdrop close it. To keep it open, call{' '}
      <code>preventDefault()</code> on the Escape keydown in <code>set:onkeydown</code>, or in{' '}
      <code>onPointerDownOutside</code>. On close, focus returns to the trigger. A handler you pass to <code>DialogClose</code> or <code>DialogTrigger</code>{' '}
      runs first and can prevent the default action the same way.
    </p>

    <H2 id="styling">Styling hooks</H2>
    <p>
      Every part renders a <code>data-slot</code> attribute, the stable vocabulary for selectors, tests and themes:{' '}
      <code>tabs-list</code>, <code>tabs-trigger</code>, <code>dialog-content</code>, <code>command-item</code> and so on.
      One rule themes them:
    </p>
    <ul>
      <li>Every part takes <code>class</code> for the element it renders.</li>
      <li>
        Nodes you do not compose, such as <code>[data-slot="command-input-icon"]</code> or{' '}
        <code>[data-slot="menu-item-indicator"]</code>, are styled through their <code>data-slot</code> and state
        attributes.
      </li>
      <li>
        Calendar, the InputDate family and DataTable render parts of other families, so each also takes one{' '}
        <code>classNames</code> map keyed by part name. Calendar day state is on its day button as <code>data-*</code>{' '}
        attributes.
      </li>
    </ul>
    <Code lang="css" title="src/styles/editor.css" code={`[data-slot="tabs-list"] { display: flex; gap: 0.25rem; }
[data-slot="tabs-trigger"][data-state="active"] { border-bottom: 2px solid currentColor; }

[data-slot="dialog-content"] { max-width: 28rem; padding: 1.5rem; border-radius: 12px; }
[data-slot="dialog-content"]::backdrop { background: rgb(0 0 0 / 0.5); }

[data-slot="command-item"][data-highlighted="true"] { background: var(--highlight); }`} />
    <p>
      Boolean states render as <code>data-x="true"</code> while active and are absent otherwise, as with{' '}
      <code>data-highlighted</code> above. ARIA values that need an explicit negative render <code>"true"</code> or{' '}
      <code>"false"</code>. <code>data-state</code> appears only where a family has a named state:
    </p>
    <Table
      head={['Values', 'Used by']}
      rows={[
        [<><code>open</code>, <code>closed</code></>, 'Disclosure and popup families'],
        [<><code>active</code>, <code>inactive</code></>, 'Tabs'],
        [<><code>checked</code>, <code>indeterminate</code>, <code>unchecked</code></>, 'Checkbox and Switch'],
        [<><code>on</code>, <code>off</code></>, 'Toggles'],
        [<><code>complete</code>, <code>incomplete</code></>, 'Input OTP'],
        [<><code>loading</code>, <code>complete</code>, <code>indeterminate</code></>, 'Progress'],
        [<><code>selected</code>, <code>unselected</code></>, 'Calendar day buttons'],
        [<><code>expanded</code>, <code>collapsed</code></>, 'Sidebar on desktop'],
      ]}
    />

    <H2 id="state">Controlled and uncontrolled state</H2>
    <p>Families that hold state use matching argument groups:</p>
    <Table
      head={['Controlled', 'Uncontrolled', 'Change callback']}
      rows={[
        [<code>value</code>, <code>defaultValue</code>, <code>onValueChange(value, event)</code>],
        [<code>open</code>, <code>defaultOpen</code>, <code>onOpenChange(open, event)</code>],
        [<code>checked</code>, <code>defaultChecked</code>, <code>onCheckedChange(checked, event)</code>],
      ]}
    />
    <p>
      Leave the controlled argument <code>undefined</code> and the component keeps its own state from the default.
      Pass a value and it follows yours, reporting requested changes through the callback. Families whose empty value is{' '}
      <code>null</code> treat <code>null</code> as controlled, and array values use <code>[]</code> as their controlled
      empty value. Some families add pairs on the same model, such as Toggle’s <code>pressed</code>,{' '}
      <code>defaultPressed</code> and <code>onPressedChange</code>.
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

    <H2 id="localization">Localization and direction</H2>
    <p>
      Every visible or assistive-technology string has an English default and an argument to replace it, for example{' '}
      <code>resultsLabel</code> on Command, <code>removeLabel</code> on Select, and <code>nextMonthLabel</code> or{' '}
      <code>previousMonthLabel</code> on Calendar. Calendar and the InputDate family take a BCP 47 <code>locale</code>;
      without one they use <code>&lt;html lang&gt;</code>, then <code>en-US</code>, never the machine locale, so server
      and browser render the same text.
    </p>
    <p>
      <code>DirectionProvider</code> from <code>ajo-ui/direction</code> sets the inherited text direction and an HTML{' '}
      <code>dir</code> attribute on its element. Families with horizontal keyboard movement, such as Tabs and Toolbar,
      also accept a local <code>dir</code> that wins over the provider.
    </p>
    <Code lang="tsx" code={`import { DirectionProvider } from 'ajo-ui/direction'

<DirectionProvider dir="rtl">
  <App />
</DirectionProvider>`} />

    <H2 id="utils">Component utilities</H2>
    <p><code>ajo-ui/utils</code> holds the helpers for custom components, themes and adapters:</p>
    <Table
      head={['Export', 'Role']}
      rows={[
        [<code>OmitArg</code>, 'Removes named arguments while keeping Ajo’s open argument index.'],
        [<code>FixedArgs</code>, 'Marks arguments an adapter supplies itself as unavailable to callers.'],
        [<code>part</code>, <>Builds a part from a tag or component: a default <code>data-slot</code> the caller may override, fixed attributes and a merged <code>class</code>.</>],
        [<code>clx</code>, <>Joins string class names, skipping booleans and empty values; <code>undefined</code> when none remain.</>],
        [<code>bool</code>, <>Parses boolean-ish attribute input (<code>true</code>, <code>''</code>, <code>'true'</code>).</>],
        [<code>stlx</code>, 'Joins declaration strings and property objects into an inline style.'],
      ]}
    />

    <Note kind="note" title="On this website">
      <p>
        This site uses ajo-ui’s Dialog and Command for documentation search and Tabs for the code samples on the home page,
        all styled with the site’s own CSS through the hooks described above.
      </p>
    </Note>

    <Cards items={[
      ['/docs/packages/playa', 'Playa', 'A complete theme built on these families.'],
      ['/docs/packages/cloves', 'Cloves catalog', 'The behaviors underneath, for your own components.'],
      ['/docs/ajo/components', 'Components', 'Stateless and stateful components in Ajo.'],
    ]} />
    <Source href="https://github.com/cristianfalcone/ajo-kit/blob/main/packages/ajo-ui/README.md" />
  </>
)
