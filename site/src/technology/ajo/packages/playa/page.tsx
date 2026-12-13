import { Cards, Code, H2, H3, Note, Source, Steps } from '../../../../docs/ui'

export default () => (
  <>
    <p>
      <code>ajo-ui-playa</code> is Ajo’s ready-to-use component theme for calm, crisp web apps: warm ivory by day,
      neutral near-black at night, and satin champagne gold reserved for primary actions and focus. Under the hood,
      every component is <a href="/technology/ajo/packages/ui">ajo-ui</a> with full keyboard and ARIA accessibility already wired.
    </p>
    <p>
      It ships three clean pieces: the <code>playa()</code> UnoCSS preset, 62 tree-shakeable component subpaths (such as{' '}
      <code>ajo-ui-playa/button</code>), and two standalone CSS files (<code>ajo-ui-playa/tokens.css</code> and{' '}
      <code>ajo-ui-playa/fonts.css</code>) you can even use without UnoCSS.
    </p>

    <H2 id="install">Install</H2>
    <Code lang="sh" code={`pnpm add ajo@0.2.1 ajo-ui-playa@0.3.0
pnpm add -D unocss@66.10.5`} />
    <p>
      Requires <code>ajo ^0.2.0</code> and exact <code>unocss@66.10.5</code> (verified with Vite 8.3.1) when using the
      components and preset. <code>ajo-ui</code> and the Fontsource fonts come bundled with Playa automatically.
    </p>

    <H2 id="setup">3-step setup with Kit</H2>
    <Steps>
      <li>
        <p>Add the <code>playa()</code> preset in <code>uno.config.ts</code>:</p>
        <Code lang="ts" title="uno.config.ts" code={`import { playa } from 'ajo-ui-playa'
import { defineConfig } from 'unocss'

export default defineConfig({ presets: [playa()] })`} />
      </li>
      <li>
        <p>Import Playa’s opt-in fonts (DM Sans, JetBrains Mono, and Fraunces) in your stylesheet (skip this to use system fonts):</p>
        <Code lang="css" title="src/app.css" code={`@import 'ajo-ui-playa/fonts.css';`} />
      </li>
      <li>
        <p>Wire UnoCSS next to Kit in <code>vite.config.ts</code> so the first server paint is already styled:</p>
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
      Not using Kit? Just add <code>unocss()</code> to Vite and import <code>'ajo-ui-playa/fonts.css'</code> and{' '}
      <code>'virtual:uno.css'</code> from your app entry.
    </p>

    <H2 id="usage">Use the components</H2>
    <p>
      Import each family from its own subpath. Passing <code>class</code> merges cleanly with the theme, and Lucide
      icons (<code>i-lucide-*</code>) work out of the box:
    </p>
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
      <li><strong><code>Button</code>:</strong> variants (<code>default</code> gold plate, <code>secondary</code>, <code>outline</code>, <code>ghost</code>, <code>muted-ghost</code>, <code>link</code>, <code>danger</code>, <code>danger-ghost</code>), sizes (<code>xs</code>, <code>sm</code>, <code>default</code>, <code>lg</code>, <code>icon*</code>, <code>none</code>), and <code>as="a"</code> for links. Use <code>buttonVariants()</code> to style other elements like a button.</li>
      <li><strong><code>Card</code>:</strong> renders <code>div</code> by default (or <code>article</code>, <code>section</code>, <code>form</code>, <code>a</code> via <code>as</code>) in <code>default</code> or <code>sm</code>.</li>
      <li><strong>Same accessible core:</strong> all <a href="/technology/ajo/packages/ui#state">state props</a> and <a href="/technology/ajo/packages/ui#styling">state attributes</a> from <code>ajo-ui</code> carry right through.</li>
    </ul>

    <H2 id="theme">Automatic light and dark themes (zero flash)</H2>
    <p>
      Playa follows the visitor’s OS color scheme automatically using native CSS <code>light-dark()</code> and{' '}
      <code>color-scheme: light dark</code>, so dark-mode users never see a white flash before JavaScript loads. Adding
      a <code>light</code> or <code>dark</code> class on <code>&lt;html&gt;</code> overrides it when your app offers a
      toggle:
    </p>
    <Code lang="html" title="index.html" code={`<script>
  try {
    const theme = localStorage.getItem('theme')
    if (theme === 'light' || theme === 'dark') {
      document.documentElement.classList.add(theme)
    }
  } catch {}
</script>`} />
    <Note kind="caution" title="Use tokens, not dark: utilities">
      <p>
        UnoCSS Wind4’s <code>dark:</code> variant only matches a <code>.dark</code> class, missing visitors using their
        OS dark preference. Always use Playa’s semantic color tokens (<code>bg-card</code>, <code>text-foreground</code>,{' '}
        <code>border-input</code>) so both themes adapt automatically.
      </p>
    </Note>

    <H2 id="tokens">Using tokens.css without UnoCSS</H2>
    <p>
      Want Playa’s palette and spacing in plain CSS? Import <code>ajo-ui-playa/tokens.css</code> directly (this very
      website does that!). When using <code>playa()</code>, UnoCSS already includes it as a preflight:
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
      See the <a href="https://github.com/cristianfalcone/ajo/blob/main/packages/ajo-ui-playa/README.md#stylesheets">package
      README</a> for every CSS custom property and a full toggle component example.
    </p>

    <H2 id="rules">Design rules that keep screens calm</H2>
    <H3 id="sizes">Type, spacing, and heights</H3>
    <ul>
      <li><strong>Three control heights:</strong> <code>sm</code> (32 px), <code>default</code> (36 px), and <code>lg</code> (40 px). Groups like <code>Toolbar</code>, <code>ButtonGroup</code>, and <code>InputGroup</code> pass their <code>size</code> to children so rows always align (or use <code>h-control*</code> on custom controls).</li>
      <li><strong>Consistent scale:</strong> 4 px spacing grid (4, 8, 12, 16, 24, 32, 48 px) and crisp text sizes (<code>text-xs</code> 12/16, <code>text-sm</code> 14/20 for UI, <code>text-base</code> 16/24, <code>text-xl</code> 20/28, <code>text-title</code> 28/36).</li>
      <li><strong>Typography roles:</strong> DM Sans for UI, Fraunces once per page title (<code>TypographyH1</code>), JetBrains Mono (<code>font-mono</code>) strictly for data values (IDs, tokens, logs), never labels.</li>
    </ul>

    <H3 id="fields">Zero-jump form fields</H3>
    <p>
      Pass <code>invalid={'{errors.name !== undefined}'}</code> on validated fields so Playa reserves the helper/error
      line ahead of time, preventing form layout jumps when errors appear. Use <code>FieldRow</code> to keep side-by-side
      inputs aligned on the same baseline (stacking cleanly on narrow screens):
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
      <code>FieldError</code> renders nothing when empty and accepts a validator’s <code>errors</code> list directly.
      Use <code>orientation="horizontal"</code> for inline checkboxes and switches.
    </p>

    <H3 id="states">Focus, states, and scarce gold</H3>
    <ul>
      <li><strong>Flush focus ring:</strong> one clean <code>--ring</code> ring with zero fuzzy halo (apply <code>playa-focus</code> or <code>playa-field</code> on custom inputs).</li>
      <li><strong>Gold is scarce:</strong> reserve the default gold button for the single primary action on a screen; use <code>secondary</code>, <code>outline</code>, <code>ghost</code>, or <code>danger</code> for everything else. On/off controls like switches and checkboxes use ink, not gold.</li>
      <li><strong>Stable loading buttons:</strong> <code>Button loading</code> keeps its exact width while spinning so toolbars never jitter.</li>
    </ul>

    <H3 id="direction">RTL support</H3>
    <p>
      Set <code>dir</code> and <code>lang</code> on <code>&lt;html&gt;</code> (or use <code>DirectionProvider</code>{' '}
      for subtrees), write logical utilities (<code>ps</code>, <code>pe</code>, <code>text-start</code>), and mirror
      directional icons like chevrons with <code>rtl:-scale-x-100</code>.
    </p>

    <H2 id="materials">Reusable material shortcuts and UnoCSS extraction</H2>
    <p>
      The <code>playa()</code> preset configures Wind4, Lucide icons, color/radius/shadow tokens,{' '}
      <code>aria-invalid:</code> variants, and named material shortcuts you can use in your own markup:{' '}
      <code>gilt-plate</code>, <code>panel</code>, <code>edge</code>, <code>edge-input</code>,{' '}
      <code>glass-chrome</code>, <code>glass-overlay</code>, <code>scrim</code>, and <code>navy</code> (for dark code
      and log blocks in both themes).
    </p>
    <p>
      Because UnoCSS scans only the Playa families you actually import, unused components add zero CSS. Always write
      complete class names (never assemble fragments like <code>{'`text-${tone}`'}</code>) or list dynamic icon names
      in your <code>safelist</code>:
    </p>
    <Code lang="ts" title="uno.config.ts" code={`import { playa } from 'ajo-ui-playa'
import { defineConfig } from 'unocss'

export default defineConfig({
  presets: [playa()],
  shortcuts: {
    'note-grid': 'grid gap-4 sm:grid-cols-2',
  },
  // Icons chosen from data at runtime:
  safelist: [
    'i-lucide-star',
    'i-lucide-archive',
    'i-lucide-lightbulb',
  ],
})`} />

    <Cards items={[
      ['/technology/ajo/packages/ui', 'Unstyled UI', 'The accessible component primitives underneath Playa.'],
      ['/technology/kit/build', 'Build and configuration', 'Wire CSS and UnoCSS into your Kit Vite config.'],
      ['/technology/kit/start', 'Quick start', 'See Playa running live in the official Ajo Notes starter.'],
    ]} />
    <Source href="https://github.com/cristianfalcone/ajo/blob/main/packages/ajo-ui-playa/README.md" />
  </>
)
