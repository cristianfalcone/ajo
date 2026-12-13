import { technologies, type Slug, type Technology } from '../platform.ts'

/** Each guide lives at src{href}/page.tsx. */
export type Doc = { href: string; title: string; description: string }
export type Section = { tech: Technology; pages: Doc[] }

/** A page or one of its headed sections, served by GET /api/docs. */
export type Entry = { href: string; page: string; section: string; heading?: string; example?: boolean; text: string }

function guide(slug: Slug, topics: [path: string, title: string, description: string][]): Section {
  const tech = technologies.find(item => item.slug === slug)!
  const pages = [
    { href: tech.docs, title: 'Overview', description: tech.summary },
    ...topics.map(([path, title, description]) => ({ href: `${tech.docs}/${path}`, title, description })),
  ]
  return { tech, pages }
}

/** The sidebar, titles, pagination and search share the same reading order. */
export const sections = [
  guide('ajo', [
    ['components', 'Components', 'Write stateless functions and stateful generators with plain variables and this.next().'],
    ['rendering', 'Rendering', 'HTML attributes, DOM properties, events, keys, memo, skip, refs, and SVG.'],
    ['lifecycle', 'Lifecycle', 'Automatic cleanup with this.signal, async work, error boundaries, and resets.'],
    ['context', 'Context', 'Pass shared values down a component tree without prop drilling.'],
    ['cloves', 'Cloves', 'Share reusable stateful behavior as plain functions with zero hook rules.'],
    ['server-rendering', 'Server rendering', 'Render components to HTML on the server with ajo/html and resume in the browser.'],
    ['api', 'API reference', 'Entry points, host methods, and special attributes in one quick lookup.'],
    ['packages/cloves', 'Cloves catalog', 'Ready-made UI behaviors for focus, dismissal, controlled state, and DOM sensing.'],
    ['packages/ui', 'Unstyled UI', 'Accessible, unstyled component families you can style any way you like.'],
    ['packages/playa', 'Playa', 'Calm, ready-to-use styling, design tokens, and a UnoCSS preset built on ajo-ui.'],
  ]),
  guide('kit', [
    ['start', 'Quick start', 'Set up Ajo Notes with accounts, SQLite, and live updates across tabs.'],
    ['routing', 'Routing', 'Turn folders into URLs with nested layouts, dynamic params, groups, and smooth transitions.'],
    ['loaders', 'Loaders', 'Fetch server data right beside each page with page(), layout(), parent(), and head().'],
    ['actions', 'Actions', 'Handle form submissions and writes with route actions, action(), and Valibot validation.'],
    ['api', 'API routes and middleware', 'Serve JSON endpoints under /api, share request middleware in wares.ts, and run startup hooks.'],
    ['database', 'Database', 'Query SQLite with typed Kysely queries, migrations, and seeds.'],
    ['live', 'Live updates', 'Keep open browser tabs in sync automatically using topics over server-sent events.'],
    ['build', 'Build and configuration', 'How pnpm kit build prepares your app for Ajo Engine, plus plugins and environment variables.'],
    ['packages/auth', 'Authentication', 'Add cookie sessions, CSRF protection, guards, API tokens, teams, and passkeys with ajo-kit-auth.'],
    ['packages/mail', 'Mail', 'Send validated email over SMTP or HTTP and inspect messages locally with ajo-kit-mail.'],
  ]),
  guide('engine', [
    ['run', 'Seal and run', 'Install the native binaries, compile your Kit build into bytecode, and run it locally.'],
    ['artifact', 'The artifact', 'What goes inside dist/ajo, how hashes are verified, and why startup fails closed.'],
    ['runtime', 'Runtime surface', 'The built-in runtime:* modules, supported web globals, and their limits.'],
    ['security', 'Security model', 'What Ajo Engine isolates on its own and what still belongs to the host around it.'],
  ]),
  guide('server', [
    ['start', 'Deploy your first App', 'Go from an empty folder to a live app with automatic HTTPS on a local host or DigitalOcean.'],
    ['deploy', 'Deploy an App', 'Branch targets, token deploys, rollbacks, and updating or deleting a host.'],
    ['host', 'The host', 'Custom domains, secrets, backups, and how the host keeps apps isolated.'],
  ]),
]

export const docs = sections.flatMap(section => section.pages)

/** Pagination stays inside the current technology, including its packages. */
export function locate(path: string) {
  const href = path.replace(/\/$/, '')
  for (const section of sections) {
    const { pages } = section
    const index = pages.findIndex(doc => doc.href === href)
    if (index !== -1) return { doc: pages[index], section, previous: pages[index - 1], next: pages[index + 1] }
  }
}
