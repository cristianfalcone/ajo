import type { Name } from './living/cloves'
import { repositories } from './site'

export type Slug = 'ajo' | 'kit' | 'engine' | 'server'

export type Technology = {
  slug: Slug
  name: string
  role: string
  chapter: string
  /** The chapter headline. */
  title: string
  summary: string
  /** What the layer does, in one line for the docs overview. */
  line: string
  art: Name
  alt: string
  /** Public packages that make up this layer. */
  packages: string[]
  /** What this layer is today, in the words of its own repository. */
  status: string
  docs: string
  /** The public source repository; absent while the layer's source is private. */
  source?: string
  /** What the layer gives you, each backed by its documentation; the first three headline its landing chapter. */
  features: [title: string, text: string, href: string][]
  example: { title: string; lang: 'tsx' | 'ts' | 'sh' | 'json'; code: string }
}

export const technologies: Technology[] = [
  {
    slug: 'ajo', name: 'Ajo', role: 'The interface', chapter: 'I',
    title: 'State is just a variable.',
    summary: 'A small UI library built on JSX and JavaScript generators. A stateful component is a generator: what you declare before its loop persists, and this.next() renders it again. No hooks, no dependency arrays, no rules about call order.',
    line: 'Renders components. Stateful components are generators; this.next() renders them again.',
    art: 'ajo', alt: 'A paper kite shaped like an application window, flying over a dune by the sea.',
    packages: ['ajo', 'ajo-cloves', 'ajo-ui', 'ajo-ui-playa'],
    status: 'Published on npm.',
    docs: '/docs/ajo', source: repositories.ajo,
    features: [
      ['Control over reconciliation', 'key, memo and skip decide what is compared; everything else is updated where it stands.', '/docs/ajo/rendering'],
      ['Server rendering', 'ajo/html renders the same components to HTML, and the browser continues from that DOM.', '/docs/ajo/server-rendering'],
      ['Cloves', 'Shared behavior is a plain function of the component host, with no ordering rules and no registry.', '/docs/ajo/cloves'],
      ['Generators hold state', 'Variables declared before the render loop live as long as the component. There is no separate state container to learn.', '/docs/ajo/components'],
      ['Explicit updates', 'this.next() runs your change and renders once. After the component is gone it does nothing.', '/docs/ajo/components'],
      ['Cleanup with this.signal', 'An AbortSignal that aborts when the component ends. Pass it to fetch and addEventListener.', '/docs/ajo/lifecycle'],
    ],
    example: {
      title: 'clock.tsx', lang: 'tsx', code: `import type { Stateful } from 'ajo'

export const Clock: Stateful = function* () {
  let now = new Date()

  const timer = setInterval(() => this.next(() => now = new Date()), 1000)
  this.signal.addEventListener('abort', () => clearInterval(timer))

  while (true) yield <time>{now.toLocaleTimeString()}</time>
}`,
    },
  },
  {
    slug: 'kit', name: 'Ajo Kit', role: 'The framework', chapter: 'II',
    title: 'Routes are files. Data is server truth.',
    summary: 'A full-stack framework for Ajo: file routes and nested layouts, server loaders and form actions, SQLite migrations through Kysely, and live route updates over server-sent events. Vite runs development; the build stages a closed module graph for the engine.',
    line: 'Turns components into an application: file routes, server loaders and actions, SQLite, live updates.',
    art: 'kit', alt: 'A small wooden pier linking three cabins over calm water.',
    packages: ['ajo-kit', 'ajo-kit-auth', 'ajo-kit-mail'],
    status: 'Published on npm. Pre-1.0: its API is still being refined.',
    docs: '/docs/kit', source: repositories.kit,
    features: [
      ['Loaders are server truth', 'handler.ts returns the data a page renders; parent() reads what its layouts loaded.', '/docs/kit/loaders'],
      ['SQLite and migrations', 'Kysely over SQLite, with up and down migrations from your App and its plugins in one history.', '/docs/kit/database'],
      ['Live routes', 'Loaders track topics, actions emit them, and open pages receive a fresh route payload over SSE.', '/docs/kit/live'],
      ['Routes follow files', 'page.tsx and layout.tsx under src/ become routes, with dynamic segments, catch-alls and groups.', '/docs/kit/routing'],
      ['Actions for writes', 'Named POST handlers on the route, with the action() helper for forms and validation through Valibot.', '/docs/kit/actions'],
      ['Built for the engine', 'kit build stages a closed module graph and a descriptor of what the App needs to run.', '/docs/kit/build'],
    ],
    example: {
      title: 'src/notes/[id]/handler.ts', lang: 'ts', code: `import { Missing, type Request } from 'ajo-kit'
import { db } from '/src/data'

export async function page(req: Request) {
  req.track?.(\`note:\${req.params.id}\`)
  const note = await db().selectFrom('notes')
    .select(['id', 'text']).where('id', '=', Number(req.params.id))
    .executeTakeFirst()
  if (!note) throw new Missing()
  return { note }
}

export async function head(req: Request) {
  return { title: \`Note \${req.params.id}\` }
}`,
    },
  },
  {
    slug: 'engine', name: 'Ajo Engine', role: 'The runtime', chapter: 'III',
    title: 'Sealed before it sails.',
    summary: 'A focused runtime built on QuickJS-NG. Its compiler turns a Kit build into precompiled bytecode with a manifest of hashes, capabilities and filesystem roots; the engine loads nothing else and refuses to start when anything does not match.',
    line: 'Runs a Kit application as sealed, precompiled bytecode with declared capabilities.',
    art: 'engine', alt: 'A brass clockwork mechanism sealing a scroll inside a glass bottle on the shore.',
    packages: ['ajo-engine', 'ajo-engine-compiler'],
    status: 'Pre-release. The native packages are verified on Linux x64 (Alpine musl and Freedesktop glibc).',
    docs: '/docs/engine',
    features: [
      ['Parserless production', 'The runtime executes precompiled QuickJS-NG bytecode. It has no parser, eval, REPL or Node module loader.', '/docs/engine'],
      ['Declared authority', 'Runtime modules, filesystem roots and FIFOs must be declared; a module grant never bypasses a filesystem check.', '/docs/engine/runtime'],
      ['Fail-closed startup', 'Missing or mismatched files, an unknown pin or missing required environment stop the App before it runs.', '/docs/engine/artifact'],
      ['A sealed artifact', 'A manifest records the engine pin, every chunk’s SHA-256, client assets, declared authority and the feature scan.', '/docs/engine/artifact'],
      ['What Kit needs', 'HTTP with SSE and static files, bounded fetch, SQLite with backups, and crypto including Argon2id.', '/docs/engine/runtime'],
      ['Honest limits', 'Hashes prove consistency, not publisher authenticity. The security model lists what remains open.', '/docs/engine/security'],
    ],
    example: {
      title: 'Seal and run on Linux x64', lang: 'sh', code: `pnpm add -D --save-exact ajo-engine@0.2.0 ajo-engine-compiler@0.2.0

pnpm exec kit build --compiler ajo-engine-compiler

NODE_ENV=production HOST=127.0.0.1 PORT=8080 APP_URL=http://localhost:8080 \\
  pnpm exec ajo-engine dist/ajo`,
    },
  },
  {
    slug: 'server', name: 'Ajo Server', role: 'The host', chapter: 'IV',
    title: 'A lighthouse of your own.',
    summary: 'An Alpine Linux host image with nginx and TLS, rootless Podman and an administration App. Deploy a named version from a Git branch, wait for the host’s receipt, and keep the previous image for rollback.',
    line: 'Hosts Apps in rootless containers on an Alpine Linux image, with an administration App.',
    art: 'server', alt: 'A small lighthouse whose tower is made of server racks, keeping watch over the sea.',
    packages: ['ajo-kit-server'],
    status: 'Experimental. DigitalOcean is the current image target; there is no supported release service yet.',
    docs: '/docs/server',
    features: [
      ['A reviewed image', 'An Alpine host built without network access from a reviewed package lock, with nginx, TLS and rootless Podman.', '/docs/server'],
      ['An administration App', 'Passkeys, live host data, typed operations and alerts, itself an Ajo Kit App running on the engine.', '/docs/server'],
      ['Named versions', 'Every arrival is versioned. If a new version does not answer, the host attempts to restore the previous image.', '/docs/server/deploy'],
      ['Deploy from Git', 'kit deploy builds your Containerfile and ships it; the branch decides production, staging or a private preview.', '/docs/server/deploy'],
      ['Domains and secrets', 'Verified custom domains and App environment replacement, through typed host operations.', '/docs/server/host'],
      ['Backups, stated plainly', 'Local App-data archives and an encrypted SQLite coordinator, with what each one does and does not prove.', '/docs/server/host'],
    ],
    example: {
      title: 'Deploy from a named branch', lang: 'sh', code: `pnpm add -D ajo-kit-server@0.2.0

# Seal first: kit deploy builds the Containerfile, not the App.
pnpm exec kit build --compiler /path/to/ajo-engine-compiler

pnpm exec kit deploy https://panel.example.com \\
  --token /private/deployment-token --name journal`,
    },
  },
]

export type Package = { name: string; version: string; summary: string; docs: string }

export const packages: Package[] = [
  { name: 'ajo', version: '0.2.0', summary: 'Generator components, in-place DOM reconciliation and server rendering.', docs: '/docs/ajo' },
  { name: 'ajo-kit', version: '0.4.0', summary: 'File routes, loaders, actions, SQLite migrations and live updates.', docs: '/docs/kit' },
  { name: 'ajo-kit-auth', version: '0.7.0', summary: 'Sessions, CSRF, guards, scoped tokens, passkeys and invitations.', docs: '/docs/packages/auth' },
  { name: 'ajo-kit-mail', version: '0.4.0', summary: 'One validation boundary for mail, with SMTP, HTTP and capture transports.', docs: '/docs/packages/mail' },
  { name: 'ajo-cloves', version: '0.2.0', summary: 'Reusable behaviors: controlled state, dismissal, keyboard focus and sensors.', docs: '/docs/packages/cloves' },
  { name: 'ajo-ui', version: '0.2.0', summary: 'Unstyled, accessible component families with stable styling hooks.', docs: '/docs/packages/ui' },
  { name: 'ajo-ui-playa', version: '0.2.0', summary: 'Themed components and a build-time UnoCSS preset.', docs: '/docs/packages/playa' },
  { name: 'ajo-engine', version: '0.2.0', summary: 'The native runtime for sealed applications.', docs: '/docs/engine' },
  { name: 'ajo-engine-compiler', version: '0.2.0', summary: 'Seals a Kit build into precompiled, hash-pinned bytecode.', docs: '/docs/engine/artifact' },
  { name: 'ajo-kit-server', version: '0.2.0', summary: 'kit deploy: ship an App to an Ajo Server host.', docs: '/docs/server/deploy' },
]
