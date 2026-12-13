import { repositories } from './site.ts'

export type Slug = 'ajo' | 'kit' | 'engine' | 'server'

export type Technology = {
  slug: Slug
  name: string
  role: string
  /** The headline for this layer. */
  title: string
  summary: string
  alt: string
  /** Public packages that make up this layer. */
  packages: string[]
  /** What this layer is today, in the words of its own repository. */
  status: string
  docs: string
  /** The public source location in the monorepo. */
  source: string
  /** Links from the landing page to the corresponding guides. */
  features: [title: string, text: string, href: string][]
}

export const technologies: Technology[] = [
  {
    slug: 'ajo', name: 'Ajo', role: 'Interface',
    title: 'State is a local variable.',
    summary: 'Write a component as a JavaScript generator. Each time it yields, Ajo updates the page and keeps the local state for the next render.',
    alt: 'A paper kite shaped like an application window, flying over a dune by the sea.',
    packages: ['ajo', 'ajo-cloves', 'ajo-ui', 'ajo-ui-playa'],
    status: 'Published on npm.',
    docs: '/technology/ajo', source: repositories.ajo,
    features: [
      ['Local state', 'Change a variable and call this.next() to render again.', '/technology/ajo/components'],
      ['DOM updates', 'Keep existing nodes in place as your data changes.', '/technology/ajo/rendering'],
      ['Server rendering', 'Render the same components to HTML with ajo/html.', '/technology/ajo/server-rendering'],
    ],
  },
  {
    slug: 'kit', name: 'Ajo Kit', role: 'Framework',
    title: 'A route lives in one folder.',
    summary: 'Keep each page next to the server code that loads its data. Save a note in SQLite and send the change to open tabs.',
    alt: 'A small wooden pier linking three cabins over calm water.',
    packages: ['ajo-kit', 'ajo-kit-auth', 'ajo-kit-mail'],
    status: 'Published on npm. The API may change before 1.0.',
    docs: '/technology/kit', source: repositories.kit,
    features: [
      ['Pages and data', 'Pair page.tsx with handler.ts for server reads and writes.', '/technology/kit/loaders'],
      ['SQLite', 'Write typed queries with Kysely and run migrations with pnpm kit migrate.', '/technology/kit/database'],
      ['Live updates', 'Track data in a loader and notify subscribers after a write.', '/technology/kit/live'],
    ],
  },
  {
    slug: 'engine', name: 'Ajo Engine', role: 'Runtime',
    title: 'Compile once. Verify at startup.',
    summary: 'Run your Kit app as precompiled QuickJS-NG bytecode. A manifest lists the files and permissions the runtime needs.',
    alt: 'A brass clockwork mechanism sealing a scroll inside a glass bottle on the shore.',
    packages: ['ajo-engine', 'ajo-engine-compiler'],
    status: 'Pre-release. Verified on Linux x64 (Alpine musl and Freedesktop glibc).',
    docs: '/technology/engine', source: repositories.engine,
    features: [
      ['Memory use', 'The admin app uses about 6 to 10 MiB of RAM on Engine.', '/technology/engine#capabilities'],
      ['Sealed code', 'Engine checks file hashes before it runs your app.', '/technology/engine/artifact'],
      ['Permissions', 'The manifest declares modules, directories and secrets.', '/technology/engine/runtime'],
    ],
  },
  {
    slug: 'server', name: 'Ajo Server', role: 'Hosting',
    title: 'Host apps on your own server.',
    summary: 'Deploy from Git to an Alpine Linux host. Each app gets its own container, automatic HTTPS and a place in the admin dashboard.',
    alt: 'A small lighthouse whose tower is made of server racks, keeping watch over the sea.',
    packages: ['ajo-kit-server'],
    status: 'Experimental. Signed hosts run locally or on DigitalOcean. Automated host replacement is not available yet.',
    docs: '/technology/server', source: repositories.server,
    features: [
      ['Branch deploys', 'Use pnpm kit deploy for production, staging or a private preview.', '/technology/server/deploy'],
      ['Rollback', 'If a health check fails, the host tries to restore the previous image.', '/technology/server/deploy#recovery'],
      ['Admin dashboard', 'Manage domains, secrets and logs in a browser with passkey access.', '/technology/server'],
    ],
  },
]

export type Package = { name: string; version: string; summary: string; docs: string }

export const packages: Package[] = [
  { name: 'ajo', version: '0.2.1', summary: 'Generator components, in-place DOM updates, and server HTML rendering.', docs: '/technology/ajo' },
  { name: 'ajo-kit', version: '0.5.0', summary: 'File routes, server loaders, form actions, SQLite migrations, and live updates.', docs: '/technology/kit' },
  { name: 'ajo-kit-auth', version: '0.7.1', summary: 'Cookie sessions, CSRF protection, route guards, API tokens, teams, and passkeys.', docs: '/technology/kit/packages/auth' },
  { name: 'ajo-kit-mail', version: '0.4.1', summary: 'Validated outbound email over SMTP or HTTP, with a built-in dev capture inbox.', docs: '/technology/kit/packages/mail' },
  { name: 'ajo-cloves', version: '0.2.1', summary: 'Controlled state, focus management, dismissal, and sensors for UI components.', docs: '/technology/ajo/packages/cloves' },
  { name: 'ajo-ui', version: '0.3.0', summary: 'Unstyled, accessible UI components with predictable state hooks.', docs: '/technology/ajo/packages/ui' },
  { name: 'ajo-ui-playa', version: '0.3.0', summary: 'Calm, ready-to-use component styling and design tokens over ajo-ui.', docs: '/technology/ajo/packages/playa' },
  { name: 'ajo-engine', version: '0.2.0', summary: 'Tiny native Linux runtime for running sealed Kit applications.', docs: '/technology/engine' },
  { name: 'ajo-engine-compiler', version: '0.2.0', summary: 'Compiles and seals a Kit build into hash-verified QuickJS-NG bytecode.', docs: '/technology/engine/artifact' },
  { name: 'ajo-kit-server', version: '0.3.1', summary: 'Adds kit host and kit deploy commands to ship apps to your own server.', docs: '/technology/server/deploy' },
]
