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
      { href: '/docs', title: 'Introduction', description: 'Meet the four layers of Ajo, why they exist together, and what is ready to use today.' },
      { href: '/docs/start', title: 'Quick start', description: 'Create a working app with accounts, SQLite, and live updates in under a minute.' },
      { href: '/docs/start/deploy', title: 'Deploy your first App', description: 'Go from an empty folder to a live app with automatic HTTPS on a local host or DigitalOcean.' },
    ],
  },
  {
    title: 'Ajo',
    pages: [
      { href: '/docs/ajo', title: 'Meet Ajo & install', description: 'See how generator components work in 60 seconds, then add Ajo to any project.' },
      { href: '/docs/ajo/components', title: 'Components', description: 'Write stateless functions and stateful generators with plain variables and this.next().' },
      { href: '/docs/ajo/rendering', title: 'Rendering', description: 'HTML attributes, DOM properties, events, keys, memo, skip, refs, and SVG.' },
      { href: '/docs/ajo/lifecycle', title: 'Lifecycle', description: 'Automatic cleanup with this.signal, async work, error boundaries, and resets.' },
      { href: '/docs/ajo/context', title: 'Context', description: 'Pass shared values down a component tree without prop drilling.' },
      { href: '/docs/ajo/cloves', title: 'Cloves', description: 'Share reusable stateful behavior as plain functions with zero hook rules.' },
      { href: '/docs/ajo/server-rendering', title: 'Server rendering', description: 'Render components to HTML on the server with ajo/html and resume in the browser.' },
      { href: '/docs/ajo/api', title: 'API reference', description: 'Entry points, host methods, and special attributes in one quick lookup.' },
    ],
  },
  {
    title: 'Ajo Kit',
    pages: [
      { href: '/docs/kit', title: 'How Kit works', description: 'The four special file names, the mental model, and every pnpm kit command.' },
      { href: '/docs/kit/routing', title: 'Routing', description: 'Turn folders into URLs with nested layouts, dynamic params, groups, and smooth transitions.' },
      { href: '/docs/kit/loaders', title: 'Loaders', description: 'Fetch server data right beside each page with page(), layout(), parent(), and head().' },
      { href: '/docs/kit/actions', title: 'Actions', description: 'Handle form submissions and writes with route actions, action(), and Valibot validation.' },
      { href: '/docs/kit/api', title: 'API routes and middleware', description: 'Serve JSON endpoints under /api, share request middleware in wares.ts, and run startup hooks.' },
      { href: '/docs/kit/database', title: 'Database', description: 'Query SQLite with typed Kysely queries, migrations, and seeds.' },
      { href: '/docs/kit/live', title: 'Live updates', description: 'Keep open browser tabs in sync automatically using topics over server-sent events.' },
      { href: '/docs/kit/build', title: 'Build and configuration', description: 'How pnpm kit build prepares your app for Ajo Engine, plus plugins and environment variables.' },
    ],
  },
  {
    title: 'Packages',
    pages: [
      { href: '/docs/packages/auth', title: 'Authentication', description: 'Add cookie sessions, CSRF protection, guards, API tokens, teams, and passkeys with ajo-kit-auth.' },
      { href: '/docs/packages/mail', title: 'Mail', description: 'Send validated email over SMTP or HTTP and inspect messages locally with ajo-kit-mail.' },
      { href: '/docs/packages/cloves', title: 'Cloves catalog', description: 'Ready-made UI behaviors for focus, dismissal, controlled state, and DOM sensing.' },
      { href: '/docs/packages/ui', title: 'Unstyled UI', description: 'Accessible, unstyled component families you can style any way you like.' },
      { href: '/docs/packages/playa', title: 'Playa', description: 'Calm, ready-to-use styling, design tokens, and a UnoCSS preset built on ajo-ui.' },
    ],
  },
  {
    title: 'Ajo Engine',
    pages: [
      { href: '/docs/engine', title: 'Overview', description: 'Why Kit apps run on a tiny QuickJS-NG runtime instead of Node, and where it works today.' },
      { href: '/docs/engine/run', title: 'Seal and run', description: 'Install the native binaries, compile your Kit build into bytecode, and run it locally.' },
      { href: '/docs/engine/artifact', title: 'The artifact', description: 'What goes inside dist/ajo, how hashes are verified, and why startup fails closed.' },
      { href: '/docs/engine/runtime', title: 'Runtime surface', description: 'The built-in runtime:* modules, supported web globals, and their limits.' },
      { href: '/docs/engine/security', title: 'Security model', description: 'What Ajo Engine isolates on its own and what still belongs to the host around it.' },
    ],
  },
  {
    title: 'Ajo Server',
    pages: [
      { href: '/docs/server', title: 'Overview', description: 'Turn a small Alpine Linux VM into your own app host with HTTPS, containers, and an admin UI.' },
      { href: '/docs/server/deploy', title: 'Deploy an App', description: 'Branch targets, token deploys, rollbacks, and updating or deleting a host.' },
      { href: '/docs/server/host', title: 'The host', description: 'Custom domains, secrets, backups, and how the host keeps apps isolated.' },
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
