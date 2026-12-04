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
  /** The public source location in the monorepo. */
  source?: string
  /** What the layer gives you, each backed by its documentation; the first three headline its landing chapter. */
  features: [title: string, text: string, href: string][]
  example: { title: string; lang: 'tsx' | 'ts' | 'sh' | 'json'; code: string }
}

export const technologies: Technology[] = [
  {
    slug: 'ajo', name: 'Ajo', role: 'The interface', chapter: 'I',
    title: 'State is just a variable.',
    summary: 'Forget hooks, dependency arrays, and rules about call order. In Ajo, a stateful component is an ordinary JavaScript generator: declare a variable before the loop, change it inside this.next(), and the page updates right where it stands.',
    line: 'Builds your UI with plain functions and JavaScript generators, with zero runtime dependencies.',
    art: 'ajo', alt: 'A paper kite shaped like an application window, flying over a dune by the sea.',
    packages: ['ajo', 'ajo-cloves', 'ajo-ui', 'ajo-ui-playa'],
    status: 'Published on npm.',
    docs: '/docs/ajo', source: repositories.ajo,
    features: [
      ['No hooks, no magic', 'Plain variables before the render loop hold your state. Call this.next() when you want a fresh render.', '/docs/ajo/components'],
      ['Surgical DOM updates', 'Ajo updates nodes in place and lets you control comparisons with key, memo, and skip.', '/docs/ajo/rendering'],
      ['Server HTML out of the box', 'Render the exact same components to HTML with ajo/html and pick up seamlessly in the browser.', '/docs/ajo/server-rendering'],
      ['Built-in cleanup', 'Every stateful component comes with this.signal, a standard AbortSignal that cancels listeners and fetches on unmount.', '/docs/ajo/lifecycle'],
      ['Cloves, not hook rules', 'Share reusable stateful behavior as a plain function that takes the component host. Call it anywhere, even in an if.', '/docs/ajo/cloves'],
      ['Tiny by design', 'Zero runtime dependencies and 4.1 KB minified in the browser (1.7 KB with Brotli).', '/docs/ajo'],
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
    title: 'Routes are files. Data stays on the server.',
    summary: 'Everything you need to turn components into a real web app without glue code. Drop a file in src/ to create a route, load SQLite data right next to it, handle form posts with actions, and push live updates to open tabs in two lines.',
    line: 'Full-stack framework: file routes, server loaders, form actions, SQLite, and live updates.',
    art: 'kit', alt: 'A small wooden pier linking three cabins over calm water.',
    packages: ['ajo-kit', 'ajo-kit-auth', 'ajo-kit-mail'],
    status: 'Published on npm. Pre-1.0: its API is still being refined.',
    docs: '/docs/kit', source: repositories.kit,
    features: [
      ['One folder, one feature', 'page.tsx renders the UI and handler.ts loads its data and handles form writes right beside it.', '/docs/kit/loaders'],
      ['SQLite built in', 'Query your database with typed Kysely queries and manage migrations with a single pnpm kit migrate command.', '/docs/kit/database'],
      ['Live updates in two lines', 'Call req.track() in a loader and action.emit() after a write. Every open browser tab refreshes automatically over SSE.', '/docs/kit/live'],
      ['File-based routing', 'Nested layouts, dynamic segments like [id], and route groups work straight from your src/ folder.', '/docs/kit/routing'],
      ['Forms that work before JS', 'Route actions validate input with Valibot and work with plain HTML forms as well as the action() client helper.', '/docs/kit/actions'],
      ['Ready for Ajo Engine', 'Dev runs on Vite with instant reloads; pnpm kit build packages everything cleanly for production.', '/docs/kit/build'],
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
    title: 'Small, sealed, and built to stay out of the way.',
    summary: 'Node is great for developing and building, but heavy for running dozens of small apps. Ajo Engine compiles your Kit app into verified bytecode and runs it on QuickJS-NG in about 6 to 10 MB of RAM, with explicit permissions and no JavaScript parser at runtime.',
    line: 'Runs sealed Kit apps as tiny, precompiled QuickJS-NG processes with explicit permissions.',
    art: 'engine', alt: 'A brass clockwork mechanism sealing a scroll inside a glass bottle on the shore.',
    packages: ['ajo-engine', 'ajo-engine-compiler'],
    status: 'Pre-release. Verified on Linux x64 (Alpine musl and Freedesktop glibc).',
    docs: '/docs/engine', source: repositories.engine,
    features: [
      ['Tiny memory footprint', 'Runs typical Kit apps in around 6 to 10 MB of RAM, instead of the ~85 MB the same app needs on Node.', '/docs/engine'],
      ['Locked down at build time', 'Production runs precompiled bytecode with no parser, no eval, and no surprise imports. If a hash mismatches, it refuses to start.', '/docs/engine/artifact'],
      ['Explicit permissions', 'Every runtime module, folder, and secret your app touches is declared in its manifest. Nothing slips through by accident.', '/docs/engine/runtime'],
      ['Batteries for Kit apps', 'Includes HTTP/1.1 with SSE, SQLite with online backups, bounded fetch, and modern cryptography including Argon2id.', '/docs/engine/runtime'],
      ['Zero runtime dependencies', 'Ships as static Linux x64 binaries with no Node process or shell required in your production container.', '/docs/engine/run'],
      ['Honest security boundaries', 'Clear documentation of what the engine guarantees itself and what belongs to the host around it.', '/docs/engine/security'],
    ],
    example: {
      title: 'Seal and run on Linux x64', lang: 'sh', code: `pnpm add --save-optional --save-exact ajo-engine@0.2.0 ajo-engine-compiler@0.2.0

pnpm kit build

NODE_ENV=production HOST=127.0.0.1 PORT=8080 APP_URL=http://localhost:8080 \\
  pnpm exec ajo-engine dist/ajo`,
    },
  },
  {
    slug: 'server', name: 'Ajo Server', role: 'The host', chapter: 'IV',
    title: 'Your own mini-PaaS on a cheap machine.',
    summary: 'Host many apps on a single 1 GB VPS without paying platform markups or wrestling with server setup. Ajo Server gives you a signed Alpine Linux host image with automatic HTTPS, isolated containers, a built-in admin app, and one-command deploys straight from Git.',
    line: 'Turns a 1 GB Linux VM into your own app host with HTTPS, isolated containers, and an admin UI.',
    art: 'server', alt: 'A small lighthouse whose tower is made of server racks, keeping watch over the sea.',
    packages: ['ajo-kit-server'],
    status: 'Experimental. Signed hosts run locally or on DigitalOcean; automated host replacement is not built yet.',
    docs: '/docs/server', source: repositories.server,
    features: [
      ['One command to ship', 'Run pnpm kit deploy: main goes to production, staging goes to staging, and any other branch gets a private preview URL.', '/docs/server/deploy'],
      ['Automatic HTTPS and rollback', 'Every app gets its own TLS certificate automatically. If a new version fails to start, the host rolls back to the previous one.', '/docs/server/deploy'],
      ['Built-in admin app', 'Manage apps, secrets, custom domains, tokens, and live logs from a clean browser UI secured with passkeys.', '/docs/server'],
      ['Test locally, deploy anywhere', 'Spin up the exact same host image on your Linux machine with QEMU, or launch a DigitalOcean Droplet with one command.', '/docs/start/deploy'],
      ['Strict isolation by default', 'Every app runs in its own rootless Podman container with resource limits, so one noisy app stays contained.', '/docs/server/host'],
      ['No black boxes', 'Clear limits, signed releases, and plain documentation of what is ready today and what is still coming.', '/docs/server'],
    ],
    example: {
      title: 'Deploy from a named branch', lang: 'sh', code: `pnpm add -D ajo-kit-server
pnpm add --save-optional --save-exact ajo-engine@0.2.0 ajo-engine-compiler@0.2.0

pnpm kit host create --provider digitalocean --name apps.example.com
pnpm kit deploy`,
    },
  },
]

export type Package = { name: string; version: string; summary: string; docs: string }

export const packages: Package[] = [
  { name: 'ajo', version: '0.2.1', summary: 'Generator components, in-place DOM updates, and server HTML rendering.', docs: '/docs/ajo' },
  { name: 'ajo-kit', version: '0.5.0', summary: 'File routes, server loaders, form actions, SQLite migrations, and live updates.', docs: '/docs/kit' },
  { name: 'ajo-kit-auth', version: '0.7.1', summary: 'Cookie sessions, CSRF protection, route guards, API tokens, teams, and passkeys.', docs: '/docs/packages/auth' },
  { name: 'ajo-kit-mail', version: '0.4.1', summary: 'Validated outbound email over SMTP or HTTP, with a built-in dev capture inbox.', docs: '/docs/packages/mail' },
  { name: 'ajo-cloves', version: '0.2.1', summary: 'Reusable UI behaviors: controlled state, focus management, dismissal, and sensors.', docs: '/docs/packages/cloves' },
  { name: 'ajo-ui', version: '0.3.0', summary: 'Unstyled, accessible UI components with predictable state hooks.', docs: '/docs/packages/ui' },
  { name: 'ajo-ui-playa', version: '0.3.0', summary: 'Calm, ready-to-use component styling and design tokens over ajo-ui.', docs: '/docs/packages/playa' },
  { name: 'ajo-engine', version: '0.2.0', summary: 'Tiny native Linux runtime for running sealed Kit applications.', docs: '/docs/engine' },
  { name: 'ajo-engine-compiler', version: '0.2.0', summary: 'Compiles and seals a Kit build into hash-verified QuickJS-NG bytecode.', docs: '/docs/engine/artifact' },
  { name: 'ajo-kit-server', version: '0.3.1', summary: 'Adds kit host and kit deploy commands to ship apps to your own server.', docs: '/docs/server/deploy' },
]
