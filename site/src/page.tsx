import type { Stateless } from 'ajo'
import { Tabs, TabsContent, TabsList, TabsTrigger } from 'ajo-ui/tabs'
import { Art, shape, Stars } from './components/art'
import Code from './components/code'
import Install from './components/install'
import Living from './components/living'
import Seaside from './components/seaside'
import { Lanterns } from './components/lanterns'
import lanterns from './components/lanterns.tsx?raw'
import { packages, technologies, type Technology } from './platform'

const [ajo, kit, engine, server] = technologies

export default () => (
  <div class="landing">
    <Hero />
    <Map />
    <Chapter tech={ajo}>
      <figure class="demo">
        <div class="demo-stage" aria-label="A live Ajo component">
          <Lanterns attr:class="demo-lanterns" />
        </div>
        <Code code={lanterns} lang="tsx" title="lanterns.tsx" />
        <figcaption class="demo-note">This live demo is imported directly from the site’s own source. Its browser runtime, ajo {packages.find(item => item.name === 'ajo')!.version}, is 4.2 KB minified (1.7 KB with Brotli).</figcaption>
      </figure>
    </Chapter>
    <Chapter tech={kit}>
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
    <Chapter tech={engine}>
      <ol class="pipeline">
        <li>
          <span class="pipeline-step">pnpm kit build</span>
          <span class="pipeline-out">.ajo/compiler.json</span>
          <p>Bundles your app, checks imports, and lists the exact permissions it needs.</p>
        </li>
        <li>
          <span class="pipeline-step">ajo-engine-compiler</span>
          <span class="pipeline-out">dist/ajo/manifest.json</span>
          <p>Compiles every module into verified bytecode and seals it with SHA-256 hashes.</p>
        </li>
        <li>
          <span class="pipeline-step">ajo-engine dist/ajo</span>
          <span class="pipeline-out">~6 to 10 MB RAM</span>
          <p>Checks every file and hash on startup, then serves HTTP, live updates, and SQLite.</p>
        </li>
      </ol>
    </Chapter>
    <Chapter tech={server}>
      <Code code={server.example.code} lang={server.example.lang} title={server.example.title} />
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
        <p class="eyebrow">Your own web stack</p>
        <h1 id="hero-title" tabIndex={-1}>Small pieces, <em class="gilt gilt-sheen">a whole application.</em></h1>
        <p class="lead">Build UI with plain JavaScript generators instead of hooks. Add Kit for routes, SQLite, and live updates. Ship dozens of tiny apps to a cheap server you actually own.</p>
        <div class="actions">
          <a class="button button-gold" href="/docs/start">Build your first app</a>
          <Install command="pnpm create ajo notes" />
        </div>
      </div>
    </div>
  </section>
)

/** The sea's two shorelines, in a 1440 × 40 box: where it meets the dune, and where it meets the page. */
const shore = { top: 'M0 22C240 10 420 34 720 20S1200 8 1440 24', bottom: 'M0 20C260 44 540 12 720 26S1180 40 1440 18' }

/** Below the dune, the sea, and on it the four islands of the story. */
const Map = () => (
  <div class="sea" data-wall style={`--sea-top: ${shape(shore.top + 'V40H0Z', 40)}; --sea-bottom: ${shape(shore.bottom + 'V0H0Z', 40)}`}>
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
              <Living name={tech.art} class="map-art" />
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

type ChapterArgs = { tech: Technology; children?: unknown }

const Chapter: Stateless<ChapterArgs> = ({ tech, children }) => (
  <section class={`chapter chapter-${tech.slug}`} id={tech.slug} aria-labelledby={`${tech.slug}-title`}>
    <div class="wrap chapter-grid">
      <div class="chapter-art">
        <Living name={tech.art} alt={tech.alt} class="art" />
      </div>
      <div class="chapter-text">
        <p class="chapter-mark"><span class="gilt">Chapter {tech.chapter}</span> · {tech.name}, {tech.role.toLowerCase()}</p>
        <h2 id={`${tech.slug}-title`}>{tech.title}</h2>
        <p class="chapter-summary">{tech.summary}</p>
        <dl class="facts">
          {tech.features.slice(0, 3).map(([term, text]) => (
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
          <p>Use Ajo alone for a single widget, or snap the whole stack together. Every layer is its own small package on npm.</p>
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
    <Art name="path" class="art shore-art" alt="A sandy path through the dunes toward a distant lighthouse." />
    <div class="wrap shore-copy">
      <h2 id="shore-title">Every story begins <em class="gilt">at the shore.</em></h2>
      <p>Spin up a working app in under a minute, then go as far as you need: UI, SQLite, live updates, or a host of your own.</p>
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
      <form method="post" action="?/add" set:onsubmit={add.submit}>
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
