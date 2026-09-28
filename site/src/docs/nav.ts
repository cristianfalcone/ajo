/** One documentation page. `href` is its route; the file lives at src{href}/page.tsx. */
export type Doc = { href: string; title: string; description: string }

export type Section = { title: string; pages: Doc[] }

/** One searchable passage: a page, or one of its headed sections (served by GET /api/docs). */
export type Entry = { href: string; page: string; section: string; heading?: string; text: string }

/** The documentation, in reading order. The sidebar, titles, pagination and search all derive from it. */
export const sections: Section[] = [
  {
    title: 'Begin',
    pages: [
      { href: '/docs', title: 'Introduction', description: 'What Ajo is, how its four layers fit together, and how far along each one is.' },
      { href: '/docs/start', title: 'Quick start', description: 'Create an App from the official starter with pnpm create ajo and run it locally.' },
      { href: '/docs/start/deploy', title: 'Deploy your first App', description: 'From an empty directory to a live App over HTTPS, on a local host or on DigitalOcean.' },
    ],
  },
  {
    title: 'Ajo',
    pages: [
      { href: '/docs/ajo', title: 'Installation', description: 'Add Ajo to a project, configure the JSX runtime and render a component.' },
      { href: '/docs/ajo/components', title: 'Components', description: 'Stateless functions, stateful generators, this.next() and fresh arguments.' },
      { href: '/docs/ajo/rendering', title: 'Rendering', description: 'Attributes and properties, events, keys, memo, skip, refs and SVG.' },
      { href: '/docs/ajo/lifecycle', title: 'Lifecycle', description: 'this.signal, cleanup, async work, error boundaries and ending a component.' },
      { href: '/docs/ajo/context', title: 'Context', description: 'Share values down a component tree with context().' },
      { href: '/docs/ajo/cloves', title: 'Cloves', description: 'Reusable stateful logic as plain functions of the component host.' },
      { href: '/docs/ajo/server-rendering', title: 'Server rendering', description: 'Render components to HTML with ajo/html and continue on the client.' },
      { href: '/docs/ajo/api', title: 'API reference', description: 'The entry points, the stateful host and the special attributes, with the full reference in the README.' },
    ],
  },
  {
    title: 'Ajo Kit',
    pages: [
      { href: '/docs/kit', title: 'Project setup', description: 'The files a Kit application needs, and the kit command line.' },
      { href: '/docs/kit/routing', title: 'Routing', description: 'Pages, layouts, dynamic segments, groups, navigation and pending states.' },
      { href: '/docs/kit/loaders', title: 'Loaders', description: 'Read server data with page() and layout(), combine it with parent() and set head().' },
      { href: '/docs/kit/actions', title: 'Actions', description: 'Handle writes with route actions, the action() helper and validation.' },
      { href: '/docs/kit/api', title: 'API routes and middleware', description: 'HTTP method handlers under /api, send(), wares.ts and the bootstrap hook.' },
      { href: '/docs/kit/database', title: 'Database', description: 'SQLite through Kysely, migrations, seeds and data on disk.' },
      { href: '/docs/kit/live', title: 'Live updates', description: 'Topics, SSE route payloads, the route cache and its scope.' },
      { href: '/docs/kit/build', title: 'Build and configuration', description: 'kit build, the engine descriptor, plugins and the Vite and Node APIs.' },
    ],
  },
  {
    title: 'Packages',
    pages: [
      { href: '/docs/packages/auth', title: 'Authentication', description: 'ajo-kit-auth: sessions, CSRF, guards, tokens, teams, passkeys and more.' },
      { href: '/docs/packages/mail', title: 'Mail', description: 'ajo-kit-mail: validated messages, transports and delivery outcomes.' },
      { href: '/docs/packages/cloves', title: 'Cloves catalog', description: 'ajo-cloves: ready-made behaviors for interaction, focus and sensing.' },
      { href: '/docs/packages/ui', title: 'Unstyled UI', description: 'ajo-ui: accessible component families with stable styling hooks.' },
      { href: '/docs/packages/playa', title: 'Playa', description: 'ajo-ui-playa: themed components, a UnoCSS preset, plain CSS tokens and the rules its families keep.' },
    ],
  },
  {
    title: 'Ajo Engine',
    pages: [
      { href: '/docs/engine', title: 'Overview', description: 'What the engine is, what it is not, and the verified platforms.' },
      { href: '/docs/engine/run', title: 'Seal and run', description: 'Install the native pair, seal a Kit build and run it.' },
      { href: '/docs/engine/artifact', title: 'The artifact', description: 'The sealed directory, its manifest, the feature scan and fail-closed loading.' },
      { href: '/docs/engine/runtime', title: 'Runtime surface', description: 'The runtime modules, web globals and the limits of each.' },
      { href: '/docs/engine/security', title: 'Security model', description: 'What the engine enforces, and the residuals it documents.' },
    ],
  },
  {
    title: 'Ajo Server',
    pages: [
      { href: '/docs/server', title: 'Overview', description: 'The host image, its signed releases, its administration App and the current status.' },
      { href: '/docs/server/deploy', title: 'Deploy an App', description: 'The App image, branch targets, SSH and token credentials, recovery, and updating or deleting a host.' },
      { href: '/docs/server/host', title: 'The host', description: 'Domains, secrets, backups and the privilege model of an Ajo Server host.' },
    ],
  },
]

export const docs: Doc[] = sections.flatMap(section => section.pages)

/** Finds a page and its neighbours in reading order. */
export function locate(path: string) {
  const href = path !== '/' ? path.replace(/\/$/, '') : path
  const index = docs.findIndex(doc => doc.href === href)
  if (index < 0) return undefined
  const section = sections.find(item => item.pages.includes(docs[index]))!
  return { doc: docs[index], section, previous: docs[index - 1], next: docs[index + 1] }
}
