import { Cards, Code, H2, Note, Source, Steps, Table } from '../../ui'

export default () => (
  <>
    <p>
      <code>ajo-ui-playa</code> is a themed component library for Ajo. Its families are the accessible{' '}
      <a href="/docs/packages/ui">ajo-ui</a> components with Playa’s visual design applied, and its styles come from a
      build-time UnoCSS preset rather than a stylesheet you import. The official starter builds its pages and forms with
      it.
    </p>
    <p>
      The package has two deliberately separate surfaces. The root exports only <code>playa()</code>, the UnoCSS preset
      your build configuration reads. Each of the 62 family subpaths, such as <code>ajo-ui-playa/button</code>, exports
      runtime components. There is no root barrel for the components.
    </p>

    <H2 id="install">Install</H2>
    <Code lang="sh" code={`pnpm add ajo@0.1.35 ajo-ui-playa@0.1.2
pnpm add -D unocss@66.7.2`} />
    <p>
      <code>ajo ^0.1.35</code> and <code>unocss</code> are peers, and the UnoCSS peer is exact: this release is verified
      against UnoCSS 66.7.2 with Vite 8.0.16. UnoCSS is build tooling, not a browser dependency. <code>ajo-ui</code>{' '}
      arrives as a dependency of Playa; a themed application does not declare or import it.
    </p>

    <H2 id="setup">Set up UnoCSS</H2>
    <Steps>
      <li>
        <p>Add the preset to the application’s UnoCSS configuration.</p>
        <Code lang="ts" title="uno.config.ts" code={`import { playa } from 'ajo-ui-playa'
import { defineConfig } from 'unocss'

export default defineConfig({ presets: [playa()] })`} />
      </li>
      <li>
        <p>
          Register the UnoCSS Vite plugin next to Kit’s, and let Kit load the generated stylesheet. With{' '}
          <code>css</code>, Kit includes <code>virtual:uno.css</code> in the page before hydration. This is the starter’s
          configuration:
        </p>
        <Code lang="ts" title="vite.config.ts" code={`import { defineConfig } from 'vite'
import { kit } from 'ajo-kit/vite'
import unocss from 'unocss/vite'

export default defineConfig({
  optimizeDeps: { exclude: ['ajo-kit/client'] },
  plugins: [...kit({ css: ['virtual:uno.css'] }), unocss()],
})`} />
      </li>
    </Steps>
    <p>
      Without Kit, add <code>unocss()</code> to the Vite plugins and import the stylesheet from the application entry
      with <code>import 'virtual:uno.css'</code>. Playa publishes no precompiled CSS, and there is no{' '}
      <code>ajo-ui-playa/vite</code> wrapper.
    </p>

    <H2 id="usage">Use the components</H2>
    <p>Import each family from its subpath. Family imports are side-effect-free and tree-shakeable.</p>
    <Code lang="tsx" title="src/notes/note-card.tsx" code={`import Button from 'ajo-ui-playa/button'
import { Card, CardAction, CardContent, CardDescription, CardFooter, CardHeader, CardTitle } from 'ajo-ui-playa/card'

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
      <Button size="sm" variant="outline" as="a" href="/notes">All notes</Button>
    </CardFooter>
  </Card>
)`} />
    <ul>
      <li>
        <code>Button</code> takes a <code>variant</code> (<code>default</code>, <code>secondary</code>,{' '}
        <code>outline</code>, <code>ghost</code>, <code>muted-ghost</code>, <code>link</code>, <code>danger</code>,{' '}
        <code>danger-ghost</code>) and a <code>size</code> (<code>default</code>, <code>xs</code>, <code>sm</code>,{' '}
        <code>lg</code>, <code>icon</code>, <code>icon-xs</code>, <code>icon-sm</code>, <code>icon-lg</code>,{' '}
        <code>none</code>). With <code>as="a"</code> and an <code>href</code> it renders a link.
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

    <H2 id="catalog">Catalog</H2>
    <Table
      head={['Group', 'Family subpaths']}
      rows={[
        ['Actions and status', <><code>alert</code>, <code>alert-dialog</code>, <code>button</code>, <code>button-group</code>, <code>chip</code>, <code>marker</code>, <code>spinner</code></>],
        ['Content and layout', <><code>aspect-ratio</code>, <code>attachment</code>, <code>breadcrumb</code>, <code>bubble</code>, <code>card</code>, <code>empty</code>, <code>item</code>, <code>kbd</code>, <code>label</code>, <code>pagination</code>, <code>scroll-area</code>, <code>separator</code>, <code>skeleton</code>, <code>table</code>, <code>typography</code></>],
        ['Inputs and selection', <><code>checkbox</code>, <code>checkbox-group</code>, <code>field</code>, <code>input</code>, <code>input-date</code>, <code>input-group</code>, <code>input-otp</code>, <code>radio-group</code>, <code>select</code>, <code>slider</code>, <code>switch</code>, <code>textarea</code>, <code>toggle</code>, <code>toggle-group</code></>],
        ['Navigation and overlays', <><code>accordion</code>, <code>collapsible</code>, <code>command</code>, <code>context-menu</code>, <code>dialog</code>, <code>direction</code>, <code>drawer</code>, <code>menu</code>, <code>menubar</code>, <code>navigation-menu</code>, <code>popover</code>, <code>sidebar</code>, <code>tabs</code>, <code>toast</code>, <code>toolbar</code>, <code>tooltip</code></>],
        ['Data and media', <><code>avatar</code>, <code>calendar</code>, <code>carousel</code>, <code>chart</code>, <code>data-table</code>, <code>message</code>, <code>message-scroller</code>, <code>progress</code>, <code>resizable</code>, <code>virtual-list</code></>],
      ]}
    />
    <p>
      Families that wrap an ajo-ui family render its components underneath, so ajo-ui’s keyboard behavior, ARIA wiring,{' '}
      <a href="/docs/packages/ui#state">state arguments</a> and <a href="/docs/packages/ui#styling">state attributes</a>{' '}
      carry over.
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
        <strong>Tokens.</strong> Semantic colors: <code>background</code> and <code>foreground</code>; <code>card</code>,{' '}
        <code>popover</code>, <code>primary</code>, <code>secondary</code>, <code>muted</code>, <code>accent</code>,{' '}
        <code>danger</code>, <code>success</code>, <code>warning</code> and <code>info</code>, each with a{' '}
        <code>-foreground</code> pair; and <code>border</code>, <code>input</code> and <code>ring</code>. A radius scale
        derived from one <code>--radius</code> variable, and <code>xs</code> and <code>lg</code> shadows.
      </li>
      <li>
        <strong>Preflights.</strong> The light values on <code>:root</code> and the dark values under a <code>.dark</code>{' '}
        class, keyframes, and component-level rules for popups, charts, drawers, toasts, scrollbars and overflow edge fades,
        with reduced-motion variants.
      </li>
      <li>
        <strong>Variants and rules.</strong> <code>aria-invalid:</code>, <code>has-aria-invalid:</code> and{' '}
        <code>pointer-coarse:</code> variants; rules such as <code>scrollbar-none</code>, <code>scroll-fade-x</code>,{' '}
        <code>shimmer</code>, and the <code>animate-in</code> and <code>animate-out</code> families.
      </li>
      <li>
        <strong>Shortcuts.</strong> <code>edge</code> and <code>edge-input</code> hairlines, the <code>glass-chrome</code>,{' '}
        <code>glass</code> and <code>glass-overlay</code> surfaces, and the <code>playa-*</code> component recipes.
      </li>
    </ul>
    <p>
      To switch to dark mode, put the <code>dark</code> class on an ancestor such as <code>&lt;html&gt;</code>. The
      variables, global rules, keyframes and preflights are emitted in every build, whichever families you import.
    </p>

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
  // Rendered as \`i-lucide-\${note.icon}\`, so no source file contains them.
  safelist: ['i-lucide-star', 'i-lucide-archive', 'i-lucide-lightbulb'],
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
    <Source href="https://github.com/cristianfalcone/ajo-kit/blob/main/packages/ajo-ui-playa/README.md" label="ajo-ui-playa README" />
  </>
)
