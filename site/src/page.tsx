import type { Stateless } from 'ajo'
import { Tabs, TabsContent, TabsList, TabsTrigger } from 'ajo-ui/tabs'
import { Art, Stars } from './components/art'
import Code from './components/code'
import Install from './components/install'
import Living from './components/living'
import Seaside from './components/seaside'
import { alive } from './living/cloves'
import { Lanterns } from './components/lanterns'
import lanterns from './components/lanterns.tsx?raw'
import { packages, technologies, type Technology } from './platform'

const [ajo, kit, engine, server] = technologies

export default () => (
  <div class="landing">
    <Hero />
    <Map />
    <Chapter tech={ajo} facts={[
      ['In-place reconciliation', 'Keys, memo and skip give you control; the rest of the DOM is updated where it stands.'],
      ['Server rendering', 'ajo/html renders the same components to a string, or chunk by chunk through a callback.'],
      ['Cloves', 'Shared behavior is a plain function of the component host. No hook rules.'],
    ]}>
      <figure class="demo">
        <div class="demo-stage" aria-label="A live Ajo component">
          <Lanterns attr:class="demo-lanterns" />
        </div>
        <Code code={lanterns} lang="tsx" title="lanterns.tsx" />
        <figcaption class="demo-note">This component is the one rendered above, imported from the site’s own source. Its browser runtime, ajo 0.1.35, is 4.5 KB minified.</figcaption>
      </figure>
    </Chapter>
    <Chapter tech={kit} facts={[
      ['Loaders and actions', 'handler.ts sits next to page.tsx and owns reads, writes and metadata.'],
      ['SQLite and migrations', 'Kysely queries, qualified migrations and transactional writes.'],
      ['Live routes', 'Loaders track topics; actions emit them; open pages receive fresh data over SSE.'],
    ]}>
      <Tabs defaultValue="handler" class="code-tabs">
        <TabsList aria-label="A route and its data">
          <TabsTrigger value="handler">handler.ts</TabsTrigger>
          <TabsTrigger value="page">page.tsx</TabsTrigger>
          <TabsTrigger value="tree">Files</TabsTrigger>
        </TabsList>
        <TabsContent value="handler"><Code code={routeHandler} lang="ts" title="src/notes/handler.ts" /></TabsContent>
        <TabsContent value="page"><Code code={routePage} lang="tsx" title="src/notes/page.tsx" /></TabsContent>
        <TabsContent value="tree"><Code code={routeTree} lang="text" title="Routes follow files" /></TabsContent>
      </Tabs>
    </Chapter>
    <Chapter tech={engine} facts={[
      ['No parser in production', 'The runtime loads precompiled bytecode; it has no eval, REPL or Node module loader.'],
      ['Declared authority', 'Capabilities, filesystem roots and FIFOs are named in the manifest and checked.'],
      ['Fail closed', 'Missing files, hash or pin mismatches and absent environment stop startup.'],
    ]}>
      <ol class="pipeline">
        <li>
          <span class="pipeline-step">kit build</span>
          <span class="pipeline-out">.ajo/compiler.json</span>
          <p>A closed server graph, client assets, compiled migrations and the App’s declared authority.</p>
        </li>
        <li>
          <span class="pipeline-step">ajo-engine-compiler</span>
          <span class="pipeline-out">dist/ajo/manifest.json</span>
          <p>One bytecode chunk per module, each with its SHA-256, plus the exact engine pin.</p>
        </li>
        <li>
          <span class="pipeline-step">ajo-engine dist/ajo</span>
          <span class="pipeline-out">HTTP, SSE, SQLite</span>
          <p>Every file, hash, capability and root is checked before the entry module runs.</p>
        </li>
      </ol>
    </Chapter>
    <Chapter tech={server} facts={[
      ['A reviewed host image', 'Alpine from a locked package set, nginx with TLS, rootless Podman and resource limits.'],
      ['An administration App', 'Passkeys, live host data, typed operations, App secrets and custom domains.'],
      ['Named versions', 'Each arrival gets a named version; if the new one does not answer, the host attempts to restore the previous image.'],
    ]}>
      <Code code={deploy} lang="sh" title="From the App directory, on a named branch" />
    </Chapter>
    <Ecosystem />
    <Shore />
  </div>
)

const Hero = () => (
  <section class="hero" data-wall aria-labelledby="hero-title">
    <Stars points={[[6, 12, 9], [21, 9, 6], [36, 16, 5], [51, 11, 8], [60, 30, 5], [74, 9, 11], [93, 24, 7], [44, 36, 5]]} />
    <Seaside />
    <div class="wrap hero-grid">
      <div class="hero-copy">
        <p class="eyebrow">Once upon a component</p>
        <h1 id="hero-title" tabIndex={-1}>Small pieces, <em class="gilt gilt-sheen">a whole application.</em></h1>
        <p class="lead">Ajo is a UI library built on JavaScript generators, and a small platform around it: Kit for routes and data, Engine to run sealed applications, and Server to host them on a machine you control.</p>
        <div class="actions">
          <a class="button button-gold" href="/docs/start">Begin the story</a>
          <Install command="pnpm add ajo" />
        </div>
      </div>
    </div>
  </section>
)

/** The sea's two shorelines, in a 1440 × 40 box: where it meets the dune, and where it meets the page. */
const shore = { top: 'M0 22C240 10 420 34 720 20S1200 8 1440 24', bottom: 'M0 20C260 44 540 12 720 26S1180 40 1440 18' }

/** An SVG shape as a CSS image, for masks. */
const shape = (d: string) =>
  `url("data:image/svg+xml,${encodeURIComponent(`<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 1440 40' preserveAspectRatio='none'><path d='${d}'/></svg>`)}")`

/** Below the dune, the sea, and on it the four islands of the story. */
const Map = () => (
  <div class="sea" data-wall style={`--sea-top: ${shape(shore.top + 'V40H0Z')}; --sea-bottom: ${shape(shore.bottom + 'V0H0Z')}`}>
    <svg xmlns="http://www.w3.org/2000/svg" class="foam foam-top" viewBox="0 0 1440 40" preserveAspectRatio="none" aria-hidden="true">
      <path d={shore.top} vector-effect="non-scaling-stroke" />
      <path d={shore.top} transform="translate(0 6)" vector-effect="non-scaling-stroke" />
    </svg>
    <nav class="map wrap" aria-label="The four chapters">
      <svg xmlns="http://www.w3.org/2000/svg" class="map-path" viewBox="0 0 1200 120" preserveAspectRatio="none" aria-hidden="true">
        <path d="M40 80C200 20 320 110 460 70S740 10 860 60 1080 110 1160 40" vector-effect="non-scaling-stroke" />
      </svg>
      <ol>
        {technologies.map(tech => (
          <li key={tech.slug}>
            <a href={`#${tech.slug}`}>
              {alive(tech.art) ? <Living name={tech.art} class="map-art" /> : <Art name={tech.art} class="art map-art" />}
              <span class="map-chapter">Chapter {tech.chapter}</span>
              <span class="map-name">{tech.name}</span>
              <span class="map-role">{tech.role}</span>
            </a>
          </li>
        ))}
      </ol>
    </nav>
    <svg xmlns="http://www.w3.org/2000/svg" class="foam foam-bottom" viewBox="0 0 1440 40" preserveAspectRatio="none" aria-hidden="true">
      <path d={shore.bottom} vector-effect="non-scaling-stroke" />
      <path d={shore.bottom} transform="translate(0 -6)" vector-effect="non-scaling-stroke" />
    </svg>
  </div>
)

type ChapterArgs = { tech: Technology; facts: [string, string][]; children?: unknown }

const Chapter: Stateless<ChapterArgs> = ({ tech, facts, children }) => (
  <section class={`chapter chapter-${tech.slug}`} id={tech.slug} aria-labelledby={`${tech.slug}-title`}>
    <div class="wrap chapter-grid">
      <div class="chapter-art">
        {alive(tech.art) ? <Living name={tech.art} alt={tech.alt} class="art" /> : <Art name={tech.art} alt={tech.alt} />}
      </div>
      <div class="chapter-text">
        <p class="chapter-mark"><span class="gilt">Chapter {tech.chapter}</span> · {tech.name}, {tech.role.toLowerCase()}</p>
        <h2 id={`${tech.slug}-title`}>{tech.title}</h2>
        <p class="chapter-summary">{tech.summary}</p>
        <dl class="facts">
          {facts.map(([term, text]) => (
            <div key={term}><dt>{term}</dt><dd>{text}</dd></div>
          ))}
        </dl>
        <p class="status"><span>Status</span> {tech.status}</p>
        <div class="chapter-links">
          <a class="link" href={tech.docs}>Read the {tech.name} docs</a>
          <a class="link quiet" href={`/technology/${tech.slug}`}>About {tech.name}</a>
        </div>
      </div>
      <div class="chapter-example">{children}</div>
    </div>
  </section>
)

const Ecosystem = () => (
  <section class="ecosystem" aria-labelledby="ecosystem-title">
    <div class="wrap">
      <div class="ecosystem-head">
        <Art name="cloves" class="art ecosystem-art" alt="A gilded garlic bulb with three separated cloves on the sand." />
        <div>
          <p class="eyebrow">Ajo means garlic</p>
          <h2 id="ecosystem-title">A bulb is made of <em class="gilt">cloves.</em></h2>
          <p>Every piece is its own package on npm. Take only the ones your application needs.</p>
        </div>
      </div>
      <ul class="packages">
        {packages.map(item => (
          <li key={item.name}>
            <a href={item.docs}>
              <span class="package-name">{item.name}</span>
              <span class="package-version">{item.version}</span>
              <span class="package-summary">{item.summary}</span>
            </a>
          </li>
        ))}
      </ul>
    </div>
  </section>
)

const Shore = () => (
  <section class="shore" aria-labelledby="shore-title">
    <Art name="path" class="art shore-art" alt="A sandy path through the dunes toward a distant lighthouse under a crescent moon." />
    <div class="wrap shore-copy">
      <h2 id="shore-title">Every story begins <em class="gilt">at the shore.</em></h2>
      <p>Start with a single page, then follow the path as far as your application needs to go.</p>
      <div class="actions">
        <a class="button button-gold" href="/docs/start">Read the quick start</a>
        <a class="button button-ghost" href="/docs">Browse the documentation</a>
      </div>
    </div>
  </section>
)

const routeHandler = `import type { ActionContext, Request, Response } from 'ajo-kit'
import { db } from '/src/data'

export async function page(req: Request) {
  req.track?.('notes')
  const notes = await db().selectFrom('notes').select(['id', 'text']).execute()
  return { notes }
}

export const actions = {
  async add(req: Request, _res: Response, action: ActionContext) {
    await db().insertInto('notes').values({ text: String(req.body.text) }).execute()
    action.emit('notes')
    return { ok: true }
  },
}`

const routePage = `import type { Stateful } from 'ajo'
import type { PageArgs } from 'ajo-kit'
import { action } from 'ajo-kit/client'

type Data = { notes: { id: number; text: string }[] }

const Notes: Stateful<PageArgs<Data>> = function* () {
  const add = action('add')

  for (const { data } of this) yield (
    <>
      <ul>{data?.notes.map(note => <li key={note.id}>{note.text}</li>)}</ul>
      <form method="post" set:onsubmit={add.submit}>
        <input name="text" required />
        <button disabled={add.loading}>Add</button>
      </form>
    </>
  )
}

export default Notes`

const routeTree = `src/
  layout.tsx              wraps every page
  page.tsx                /
  notes/
    handler.ts            loaders and actions for /notes
    page.tsx              /notes
    [id]/page.tsx         /notes/:id
  (account)/login/page.tsx  /login (a group adds no segment)
  wares.ts                middleware for the whole tree`

const deploy = `pnpm add -D ajo-kit-server@0.1.1

# Seal first: kit deploy builds the Containerfile, not the App.
pnpm exec kit build --compiler /path/to/ajo-engine-compiler

pnpm exec kit deploy https://panel.example.com \\
  --token /private/deployment-token --name journal`
