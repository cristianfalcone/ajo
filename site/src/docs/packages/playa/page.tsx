import { Cards, Code, H2, H3, Note, Source, Steps } from '../../ui'

export default () => (
  <>
    <p>
      <code>ajo-ui-playa</code> is a themed component library for business and operations apps built with Ajo: an ivory
      suit by day, a warm neutral near-black at night, and satin champagne gold as the one metal. Its families are the
      accessible <a href="/docs/packages/ui">ajo-ui</a> components with Playa’s design applied. The official starter
      builds its pages and forms with it.
    </p>
    <p>
      The package has three surfaces. The root exports only <code>playa()</code>, the UnoCSS preset your build
      configuration reads. Each of the 62 family subpaths, such as <code>ajo-ui-playa/button</code>, exports runtime
      components, and there is no root barrel for them. Two plain stylesheets, <code>ajo-ui-playa/tokens.css</code> and{' '}
      <code>ajo-ui-playa/fonts.css</code>, bring the materials and the faces to any page, with or without UnoCSS.
    </p>

    <H2 id="install">Install</H2>
    <Code lang="sh" code={`pnpm add ajo@0.2.0 ajo-ui-playa@0.3.0
pnpm add -D unocss@66.10.5`} />
    <p>
      <code>ajo ^0.2.0</code> is a peer. <code>unocss</code> is an optional peer, and an exact one: the preset and the
      component families need it, and this release is verified against UnoCSS 66.10.5 with Vite 8.3.1. The two
      stylesheets do not need UnoCSS; import them through a bundler that resolves package exports, such as Vite.{' '}
      <code>ajo-ui</code> and the Fontsource faces arrive as dependencies of Playa, so a themed application does not
      declare them.
    </p>

    <H2 id="setup">Set up</H2>
    <Steps>
      <li>
        <p>Add the preset to the application’s UnoCSS configuration.</p>
        <Code lang="ts" title="uno.config.ts" code={`import { playa } from 'ajo-ui-playa'
import { defineConfig } from 'unocss'

export default defineConfig({ presets: [playa()] })`} />
      </li>
      <li>
        <p>Import the faces from an application stylesheet, so they resolve from the application.</p>
        <Code lang="css" title="src/app.css" code={`@import 'ajo-ui-playa/fonts.css';`} />
      </li>
      <li>
        <p>
          Register the UnoCSS Vite plugin next to Kit’s, and give Kit both stylesheets. Kit links its <code>css</code>{' '}
          entries in the document head before hydration, so the first paint is already styled:
        </p>
        <Code lang="ts" title="vite.config.ts" code={`import { defineConfig } from 'vite'
import { kit } from 'ajo-kit/vite'
import unocss from 'unocss/vite'

export default defineConfig({
  plugins: [
    ...kit({ css: ['/src/app.css', 'virtual:uno.css'] }),
    unocss(),
  ],
})`} />
      </li>
    </Steps>
    <p>
      Without Kit, add <code>unocss()</code> to the Vite plugins and import <code>'ajo-ui-playa/fonts.css'</code> and{' '}
      <code>'virtual:uno.css'</code> from the application entry. The fonts are opt-in: leave <code>fonts.css</code> out
      and the type falls back to system faces. Playa publishes no precompiled component CSS, and there is no{' '}
      <code>ajo-ui-playa/vite</code> wrapper.
    </p>

    <H2 id="tokens">The tokens</H2>
    <p>
      <code>ajo-ui-playa/tokens.css</code> holds Playa’s materials as custom properties, together with the scheme
      contract below: no element selectors, no font faces and no network. <code>playa()</code> emits the same file as its
      first preflight, so an application that uses the preset does not import it again. A page without UnoCSS imports it
      and reads the materials by name. This site does exactly that: its base stylesheet imports the tokens after its font
      faces and paints the sea on top.
    </p>
    <Code lang="css" code={`@import 'ajo-ui-playa/tokens.css';

.summary {
  background: var(--card);
  color: var(--foreground);
  font: 0.875rem/1.25rem var(--font-body);
  border-radius: calc(var(--radius) + 0.25rem);
  box-shadow: inset 0 0 0 1px var(--border);
}`} />
    <p>
      <code>--background</code> and <code>--foreground</code> paint the page, <code>--card</code> a raised surface and{' '}
      <code>--border</code> its hairline; <code>--accent</code> is the gold tint of a selected item rather than a brand
      color. A page author mostly reaches for these roles, and the{' '}
      <a href="https://github.com/cristianfalcone/ajo-kit/blob/main/packages/ajo-ui-playa/README.md#stylesheets">package
      README</a> lists every property an application may read.
    </p>
    <p>
      <code>ajo-ui-playa/fonts.css</code> loads DM Sans, JetBrains Mono and Fraunces (its weight axis) as variable faces
      from Fontsource. Each face declares its unicode ranges, so the browser downloads only the faces and subsets a
      page’s text uses.
    </p>

    <H2 id="theme">Light and dark</H2>
    <p>
      The system color scheme is the default. <code>tokens.css</code> sets <code>color-scheme: light dark</code> on the
      root and writes every color that changes with the scheme with <code>light-dark()</code>, so a visitor who prefers
      dark gets the dark theme before any script runs. A <code>light</code> or <code>dark</code> class on the root
      element only forces a choice.
    </p>
    <p>
      Playa ships no theme toggle: the application owns the choice. Restore a saved choice before the first paint with
      an inline script in the document head:
    </p>
    <Code lang="html" title="index.html" code={`<script>
  try {
    const theme = localStorage.getItem('theme')
    if (theme === 'light' || theme === 'dark') {
      document.documentElement.classList.add(theme)
    }
  } catch {}
</script>`} />
    <p>
      The toggle removes both classes from the root, adds the one it chose and saves it under the same key. The{' '}
      <a href="https://github.com/cristianfalcone/ajo-kit/blob/main/packages/ajo-ui-playa/README.md#theme">package
      README</a> has a complete toggle built on <code>Button</code>.
    </p>
    <Note kind="caution" title="Style through the tokens">
      <p>
        Write what changes with the theme through the tokens, not <code>dark:</code> utilities. Wind4’s{' '}
        <code>dark:</code> variant matches only the <code>dark</code> class, so it misses a visitor whose system prefers
        dark and who never chose.
      </p>
    </Note>

    <H2 id="rules">The rules</H2>
    <p>
      Every family keeps these rules, and a screen built from the families keeps them when its own layout does too.
    </p>

    <H3 id="sizes">Sizes and type</H3>
    <ul>
      <li>
        Three control heights: <code>sm</code> 32 px, the default 36 px and <code>lg</code> 40 px. Button, Input,
        SelectTrigger, Toggle, ToggleGroup and InputGroup take them as <code>size</code>. Toolbar, ButtonGroup,
        ToggleGroup and InputGroup pass their <code>size</code> to every child that sets none, so a composed row has one
        height. A custom control uses <code>h-control</code>, <code>h-control-sm</code> or <code>h-control-lg</code>.
      </li>
      <li>
        One text scale on a 4 px grid, with one line height per size: <code>text-xs</code> 12/16 for captions,{' '}
        <code>text-sm</code> 14/20 for body text and every control, label and message, <code>text-base</code> 16/24 for
        reading and for inputs on phones, <code>text-xl</code> 20/28 for section headings and <code>text-title</code>{' '}
        28/36 for the page title (<code>text-2xl</code> 24/32 on phones).
      </li>
      <li>
        Spacing uses the steps 4, 8, 12, 16, 24, 32 and 48 px: fields in a group sit 24 apart, groups and page sections
        32, and the page header 24 above the content.
      </li>
      <li>
        DM Sans is the interface. Fraunces appears once per page, as its title, through <code>TypographyH1</code> from{' '}
        <code>ajo-ui-playa/typography</code>. JetBrains Mono (<code>font-mono</code>) is for values a person copies or
        compares, such as ids, versions, tokens and log lines, never for labels.
      </li>
    </ul>

    <H3 id="fields">Fields</H3>
    <p>
      A vertical <code>Field</code> is three rows, whatever its children’s order: the label, the control (at least one
      control tall) and one message line that help text and the error share. The error takes the help’s place, and the
      help stays in <code>aria-describedby</code>. Pass <code>invalid</code> to every field that can show an error, even
      as <code>false</code>: the field then keeps its message line while valid, so an error appears without moving
      anything. A field with neither help nor validation has no message row.
    </p>
    <p>
      <code>FieldRow</code> puts fields side by side inside a <code>FieldGroup</code>. Its fields share their three rows,
      so their controls keep one top when only one of them has help, an error or a label that wraps, and the row stacks
      when the group is narrower than 28rem.
    </p>
    <Code lang="tsx" title="src/apps/app-fields.tsx" code={`import {
  Field, FieldDescription, FieldError, FieldGroup,
  FieldLabel, FieldRow,
} from 'ajo-ui-playa/field'
import { Input } from 'ajo-ui-playa/input'

type Errors = { name?: string; domain?: string }

export const AppFields = ({ errors }: { errors: Errors }) => (
  <FieldGroup>
    <FieldRow>
      <Field name="app-name" invalid={errors.name !== undefined}>
        <FieldLabel>App name</FieldLabel>
        <Input name="name" />
        <FieldError>{errors.name}</FieldError>
      </Field>
      <Field name="app-domain" invalid={errors.domain !== undefined}>
        <FieldLabel>Domain</FieldLabel>
        <Input name="domain" dir="ltr" />
        <FieldDescription>
          Point its DNS here before the first deploy.
        </FieldDescription>
        <FieldError>{errors.domain}</FieldError>
      </Field>
    </FieldRow>
  </FieldGroup>
)`} />
    <p>
      <code>FieldError</code> renders nothing without a message, so it can stay in the markup, and it takes a
      validator’s <code>errors</code> list in place of children. A checkbox or switch beside its label is a{' '}
      <code>Field</code> with <code>orientation="horizontal"</code>. Placeholders take{' '}
      <code>--faint-foreground</code>, so a placeholder never reads as a value.
    </p>

    <H3 id="states">States</H3>
    <ul>
      <li>
        Focus is one ring: <code>--focus-width</code> of <code>--ring</code> (bronze by day, champagne at night), flush on
        the control’s boundary with no gap and no halo, and in the danger hue on an invalid control. A custom control
        takes the ring from <code>playa-focus</code>, and a text field from <code>playa-field</code>, which includes it.
        The preflight removes the outline from native <code>input</code>, <code>select</code> and{' '}
        <code>textarea</code>, so those need one of the two; a link, a <code>summary</code> or a custom button takes the
        ring from the preflight outline.
      </li>
      <li>
        Hover changes a color, the plate’s sheen or a link’s underline, and adds no ring. Invalid is{' '}
        <code>aria-invalid="true"</code>: the boundary and the message take the danger hue, <code>FieldError</code> puts
        a small alert icon before the message, and the label and the value keep their colors.
      </li>
      <li>
        Disabled (<code>disabled</code> or <code>aria-disabled="true"</code>) dims to <code>--disabled-opacity</code> and
        takes no pointer. Button <code>loading</code> keeps the button’s width, shows a Spinner, reports{' '}
        <code>aria-busy</code> and ignores activation until it clears.
      </li>
      <li>
        Gold is scarce. Button’s default variant wears the gold plate: give it to the one primary action on a screen,
        make every other action <code>secondary</code>, <code>outline</code>, <code>ghost</code> or <code>link</code>,
        and a destructive one <code>danger</code>. Switches, checkboxes, radios, slider ranges and progress fill with the
        text color; gold marks only focus and the selected item of a set, such as a tab, a day, the current item, a
        menu highlight or selected rows.
      </li>
    </ul>

    <H3 id="direction">Direction</H3>
    <p>
      Families follow the document’s direction: set <code>dir</code> and <code>lang</code> on{' '}
      <code>&lt;html&gt;</code>, and use <code>DirectionProvider</code> from <code>ajo-ui-playa/direction</code> only for
      a subtree that differs. Application markup uses logical utilities (<code>ps</code>, <code>pe</code>,{' '}
      <code>ms</code>, <code>me</code>, <code>start</code>, <code>end</code>, <code>text-start</code>,{' '}
      <code>rounded-s</code>, <code>border-s</code>) and flips an icon that points a direction, such as a chevron, with{' '}
      <code>rtl:-scale-x-100</code>. An icon that names an object does not flip.
    </p>

    <H2 id="usage">Use the components</H2>
    <p>Import each family from its subpath. Family imports are side-effect-free and tree-shakeable.</p>
    <Code lang="tsx" title="src/notes/note-card.tsx" code={`import { Button } from 'ajo-ui-playa/button'
import {
  Card, CardAction, CardContent, CardDescription,
  CardFooter, CardHeader, CardTitle,
} from 'ajo-ui-playa/card'

type Args = { title: string; text: string; created: string }

export default ({ title, text, created }: Args) => (
  <Card as="article">
    <CardHeader>
      <CardTitle role="heading" aria-level={2}>{title}</CardTitle>
      <CardDescription>{created}</CardDescription>
      <CardAction>
        <Button variant="ghost" size="icon-sm" aria-label="Pin note">
          <span class="i-lucide-pin" aria-hidden="true" />
        </Button>
      </CardAction>
    </CardHeader>
    <CardContent>
      <p>{text}</p>
    </CardContent>
    <CardFooter class="gap-2">
      <Button size="sm">Edit</Button>
      <Button size="sm" variant="outline" as="a" href="/notes">
        All notes
      </Button>
    </CardFooter>
  </Card>
)`} />
    <ul>
      <li>
        <code>Button</code> takes a <code>variant</code> (<code>default</code>, <code>secondary</code>,{' '}
        <code>outline</code>, <code>ghost</code>, <code>muted-ghost</code>, <code>link</code>, <code>danger</code>,{' '}
        <code>danger-ghost</code>) and a <code>size</code> (<code>default</code>, <code>sm</code>, <code>lg</code>, the
        square <code>icon</code>, <code>icon-sm</code> and <code>icon-lg</code>, the dense <code>xs</code> and{' '}
        <code>icon-xs</code> at 24 px, and <code>none</code>). With <code>as="a"</code> and an <code>href</code> it
        renders a link.
      </li>
      <li>
        <code>Card</code> renders a <code>div</code> by default, or an <code>article</code>, <code>section</code>,{' '}
        <code>form</code> or <code>a</code> through <code>as</code>, with <code>size</code> <code>default</code> or{' '}
        <code>sm</code>.
      </li>
      <li>
        <code>class</code> always styles the visible root of a component, so utilities you add, such as{' '}
        <code>gap-2</code> above, join the theme’s classes there.
      </li>
      <li>
        Families that export reusable recipes name them <code>…Variants</code>. <code>buttonVariants({'{ variant, size }'})</code>{' '}
        returns the class list of a button for another element.
      </li>
    </ul>
    <p>
      Families that wrap an ajo-ui family render its components underneath, so ajo-ui’s keyboard behavior, ARIA wiring,{' '}
      <a href="/docs/packages/ui#state">state arguments</a> and <a href="/docs/packages/ui#styling">state attributes</a>{' '}
      carry over. The families run from actions and status through content and layout, inputs and selection, navigation
      and overlays, to data and media such as <code>data-table</code> and <code>message</code>; the package README lists
      every subpath.
    </p>

    <H2 id="materials">Materials in your markup</H2>
    <p>The preset names the materials, so application markup wears them the way the families do:</p>
    <ul>
      <li>
        <code>gilt-plate</code> is the champagne plate of the one primary action; Button’s default variant already wears
        it.
      </li>
      <li>
        <code>panel</code> is the card fill with a 1 px hairline, for a group that carries meaning: a table, a metric, a
        settings section with its own save.
      </li>
      <li>
        <code>edge</code> and <code>edge-input</code> draw the hairline, or the 3:1 control boundary, inside the box.
      </li>
      <li>
        <code>glass-chrome</code> frosts a sticky bar, and <code>glass-overlay</code> a layer that floats over the page.{' '}
        <code>scrim</code> tints and blurs the backdrop of the modal <code>&lt;dialog&gt;</code> that wears it.
      </li>
      <li>
        <code>navy</code> is the carpet under code and logs; what sits on it takes the dark tokens in both themes.
      </li>
    </ul>
    <p>
      Color utilities read the roles and status hues by name, such as <code>bg-card</code>,{' '}
      <code>text-muted-foreground</code>, <code>text-faint-foreground</code>, <code>text-gold-text</code>,{' '}
      <code>bg-accent</code>, <code>bg-danger-fill</code> and <code>border-input</code>. Chart series are read as{' '}
      <code>var(--chart-1)</code> to <code>var(--chart-5)</code>.
    </p>

    <H2 id="preset">What the preset configures</H2>
    <p><code>playa()</code> takes no options. It sets up:</p>
    <ul>
      <li>
        <strong>Wind4.</strong> UnoCSS’s Wind4 preset provides the utility classes, such as <code>flex</code>,{' '}
        <code>gap-2</code> and <code>rounded-lg</code>.
      </li>
      <li>
        <strong>Lucide icons.</strong> The Icons preset with the Lucide collection, so <code>i-lucide-pin</code> renders
        that icon as an inline block.
      </li>
      <li>
        <strong>Theme.</strong> A color for every role and status hue; a radius scale in which{' '}
        <code>rounded</code> and the <code>rounded-xs</code> to <code>rounded-2xl</code> steps derive from one{' '}
        <code>--radius</code>; <code>xs</code>, <code>lg</code> and <code>xl</code> shadows from the elevation tokens;{' '}
        <code>font-sans</code>, <code>font-mono</code> and <code>font-title</code> from the three type stacks; the control
        heights and <code>text-title</code>.
      </li>
      <li>
        <strong>Preflights.</strong> <code>tokens.css</code> first, then the default focus ring, the text selection in
        gold, the faint placeholder color, keyframes, themed scrollbars and overflow edge fades. A family’s own rules come
        with its classes, so a family you never import adds nothing.
      </li>
      <li>
        <strong>Variants and rules.</strong> <code>aria-invalid:</code>, <code>has-aria-invalid:</code> and{' '}
        <code>pointer-coarse:</code> variants; rules such as <code>scrollbar-none</code>, <code>scroll-fade-x</code>,{' '}
        <code>shimmer</code>, and the <code>animate-in</code> and <code>animate-out</code> families.
      </li>
      <li>
        <strong>Shortcuts.</strong> The materials above, the designed states <code>playa-focus</code>,{' '}
        <code>playa-invalid</code>, <code>playa-disabled</code> and <code>playa-field</code>, and the families’{' '}
        <code>playa-*</code> recipes.
      </li>
    </ul>

    <H2 id="extraction">How classes are found</H2>
    <p>
      UnoCSS generates only the classes it sees. Each published Playa module carries UnoCSS’s{' '}
      <code>@unocss-include</code> marker, so the families your application imports pass through the build and contribute
      their classes; families you never import add nothing. Classes you write in your own source are found there. One
      stylesheet results, and neither UnoCSS nor the icon data reaches client JavaScript.
    </p>
    <p>
      A class that exists only at runtime cannot be found. Write every class as a complete literal, and put names you
      compute, such as an icon chosen from data, in the application’s safelist. Application-wide combinations belong in{' '}
      <code>uno.config.ts</code> as your own shortcuts:
    </p>
    <Code lang="ts" title="uno.config.ts" code={`import { playa } from 'ajo-ui-playa'
import { defineConfig } from 'unocss'

export default defineConfig({
  presets: [playa()],
  shortcuts: {
    'note-grid': 'grid gap-4 sm:grid-cols-2',
  },
  // Built as \`i-lucide-\${note.icon}\`: no source file names them.
  safelist: [
    'i-lucide-star',
    'i-lucide-archive',
    'i-lucide-lightbulb',
  ],
})`} />
    <Note kind="caution" title="Classes built from fragments">
      <p>
        A class assembled at runtime, such as <code>{'`text-${tone}`'}</code>, never appears whole in any file, so UnoCSS
        cannot generate it. Map each case to a complete class name instead, or add the results to the safelist.
      </p>
    </Note>

    <Cards items={[
      ['/docs/packages/ui', 'Unstyled UI', 'The accessible families underneath Playa.'],
      ['/docs/kit/build', 'Build and configuration', 'The Kit Vite plugin and its options.'],
      ['/docs/start', 'Quick start', 'Create a Kit application to style.'],
    ]} />
    <Source href="https://github.com/cristianfalcone/ajo-kit/blob/main/packages/ajo-ui-playa/README.md" />
  </>
)
