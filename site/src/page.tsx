import type { Stateless } from 'ajo'
import { Tabs, TabsContent, TabsList, TabsTrigger } from 'ajo-ui/tabs'
import { Arrow, LayerIcon } from './components/icons'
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
    <Overview />
    <Layer tech={ajo}>
      <figure class="demo">
        <div class="demo-stage" aria-label="A live Ajo component">
          <Lanterns attr:class="demo-lanterns" />
        </div>
        <Code code={lanterns} lang="tsx" title="lanterns.tsx" />
        <figcaption class="demo-note">This example runs the code above. Its browser runtime, ajo {packages.find(item => item.name === 'ajo')!.version}, has zero dependencies and is <a class="link" href="https://github.com/cristianfalcone/ajo/blob/main/ARCHITECTURE.md#measured-footprint">4.1 KB minified</a> (1.7 KB with Brotli).</figcaption>
      </figure>
    </Layer>
    <Layer tech={kit}>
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
    </Layer>
    <Layer tech={engine}>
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
          <span class="pipeline-out">HTTP, SQLite, SSE</span>
          <p>Checks every file and hash on startup, then serves HTTP, live updates, and SQLite.</p>
        </li>
      </ol>
    </Layer>
    <Layer tech={server}>
      <Code code={deploy} lang="sh" title="Deploy from a named branch" />
    </Layer>
    <Ecosystem />
    <Shore />
  </div>
)

const Hero = () => (
  <section class="hero" data-wall aria-labelledby="hero-title">
    <div class="wrap hero-grid">
      <div class="hero-copy">
        <p class="eyebrow"><LayerIcon name="stack" /> Ajo web platform</p>
        <h1 id="hero-title" tabIndex={-1}>Small pieces,<br /><span>one web stack.</span></h1>
        <p class="lead">Build UIs with JavaScript generators. Add routes, SQLite and live updates. Ship to a server you control.</p>
        <div class="actions">
          <a class="button button-gold" href="/technology/kit/start">Get started <Arrow /></a>
          <Install command="pnpm create ajo notes" />
        </div>
      </div>
      <Living name="server" label="Lighthouse" alt={server.alt} class="hero-art" mode="loop" />
    </div>
  </section>
)

const Overview = () => (
  <nav id="layers" class="map wrap" aria-label="Explore the stack">
    <ol>
      {technologies.map(tech => (
        <li key={tech.slug}>
          <a href={`#${tech.slug}`}>
            <LayerIcon name={tech.slug} />
            <span><strong>{tech.name}</strong><small>{tech.role}</small></span>
            <Arrow />
          </a>
        </li>
      ))}
    </ol>
  </nav>
)

type LayerArgs = { tech: Technology; children?: unknown }

const Layer: Stateless<LayerArgs> = ({ tech, children }) => (
  <section class={`layer layer-${tech.slug}`} id={tech.slug} aria-labelledby={`${tech.slug}-title`}>
    <div class="wrap layer-grid">
      <div class="layer-art">
        <Living name={tech.slug} label={tech.name} alt={tech.alt} />
      </div>
      <div class="layer-text">
        <p class="eyebrow"><LayerIcon name={tech.slug} /> {tech.name} <span>{tech.role}</span></p>
        <h2 id={`${tech.slug}-title`}>{tech.title}</h2>
        <p class="layer-summary">{tech.summary}</p>
        <dl class="facts">
          {tech.features.map(([term, text, href]) => (
            <div key={term}><dt><a href={href}>{term}</a></dt><dd>{text}</dd></div>
          ))}
        </dl>
        <p class="status"><span>Status</span> {tech.status}</p>
        <div class="layer-links">
          <a class="link" href={tech.docs}>Read the {tech.name} guide <Arrow /></a>
        </div>
      </div>
      <div class="layer-example">{children}</div>
    </div>
  </section>
)

const Ecosystem = () => (
  <section id="status" class="ecosystem" aria-labelledby="ecosystem-title">
    <div class="wrap ecosystem-grid">
      <div class="ecosystem-head">
        <p class="eyebrow"><LayerIcon name="kit" /> Packages</p>
        <h2 id="ecosystem-title">Choose the parts you need.</h2>
        <p>Start with one component or build a full app. Open a package to read its guide.</p>
        <details id="agents" class="agent-links">
          <summary>Working with a coding agent?</summary>
          <p>
            Give it the <a class="link" href="/llms.txt">guide index</a> or the{' '}
            <a class="link" href="/llms-full.txt">full text</a>. For Ajo TSX, start with{' '}
            <code>node_modules/ajo/LLMs.md</code> in your project.
          </p>
        </details>
      </div>
      <table class="packages" aria-labelledby="ecosystem-title">
        <thead>
          <tr><th scope="col">Package</th><th scope="col">Purpose</th><th scope="col">Version</th></tr>
        </thead>
        <tbody>
          {packages.map(item => (
            <tr key={item.name}>
              <th scope="row"><a href={item.docs}>{item.name}</a></th>
              <td>{item.summary}</td>
              <td class="package-version">{item.version}</td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  </section>
)

const Shore = () => (
  <section id="reading" class="shore" data-wall aria-labelledby="shore-title">
    <Seaside />
    <div class="wrap shore-copy">
      <h2 id="shore-title">Build your first app.</h2>
      <div class="actions">
        <a class="button button-gold" href="/technology/kit/start">Quick start <Arrow /></a>
        <a class="button button-ghost" href="/technology/server/start">Deploy an app</a>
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

const deploy = `pnpm add -D ajo-kit-server
pnpm add --save-optional --save-exact ajo-engine@0.2.0 ajo-engine-compiler@0.2.0

pnpm kit host create --provider digitalocean --name apps.example.com
pnpm kit deploy`
