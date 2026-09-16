export type Section = { id: string; title: string; paragraphs: string[]; code?: { label: string; text: string }; links?: { label: string; href: string }[] }
export type Guide = { slug: string; title: string; category: string; description: string; sections: Section[]; source: string }
export type Document = Pick<Guide, 'slug' | 'title' | 'category' | 'description'> & { search: string }

const github = 'https://github.com/cristianfalcone/'

export const technologies = [
  {
    slug: 'ajo', name: 'Ajo', role: 'The interface', number: '01',
    description: 'A small, composable way to build interfaces that feel alive.',
    detail: 'Write your interface in JSX. Use a plain function for a view, or a JavaScript generator when it needs state. Ajo keeps the component’s state and lifecycle in the same place as its rendering logic.',
    features: ['JSX with an automatic Ajo runtime', 'Generator components and explicit updates', 'Server rendering and DOM reconciliation'],
    source: github + 'ajo',
    code: `import type { Stateful } from 'ajo'\n\nconst Counter: Stateful = function* () {\n  let count = 0\n\n  while (true) yield (\n    <button set:onclick={() => this.next(() => count++)}>\n      Count: {count}\n    </button>\n  )\n}`,
    next: 'Ajo Kit gives these components routes, server data and a place in a full application.',
  },
  {
    slug: 'kit', name: 'Ajo Kit', role: 'The framework', number: '02',
    description: 'Routes, data and server rendering, designed to work together.',
    detail: 'Take an Ajo interface all the way to an application. File-based routes connect pages to server loaders, form actions, SQLite migrations and live updates. Vite handles local development; Kit prepares the production artifact.',
    features: ['File-based pages, layouts and server handlers', 'SQLite, Kysely and transactional migrations', 'Topic-based SSE updates and route freshness'],
    source: github + 'ajo-kit',
    code: `// src/hello/handler.ts\nexport function page() {\n  return { greeting: 'Hello from the server.' }\n}\n\n// src/hello/page.tsx\nimport type { PageArgs } from 'ajo-kit'\n\nexport default ({ data }: PageArgs<{ greeting: string }>) => (\n  <h1>{data?.greeting}</h1>\n)`,
    next: 'Kit stages a closed module graph. Ajo Engine’s compiler turns it into the artifact your server runs.',
  },
  {
    slug: 'engine', name: 'Ajo Engine', role: 'The runtime', number: '03',
    description: 'A focused JavaScript runtime for sealed Ajo applications.',
    detail: 'The compiler prepares the application before it reaches the server. The runtime then loads its sealed bytecode with a declared set of capabilities. Built on QuickJS-NG, it provides the HTTP, SQLite, crypto and fetch surfaces Kit uses.',
    features: ['A matching compiler and runtime pair', 'Precompiled bytecode with a closed module graph', 'Explicit runtime capabilities and filesystem roots'],
    source: github + 'ajo-js',
    code: `# Stage and seal the application.\npnpm exec kit build --compiler /path/to/ajo-toolchain/node_modules/.bin/ajo-engine-compiler\n\n# Run it with the matching runtime.\nNODE_ENV=production HOST=127.0.0.1 PORT=8080 APP_URL=http://localhost:8080 \\\n  /path/to/ajo-toolchain/node_modules/.bin/ajo-engine dist/ajo`,
    next: 'Ajo Server supplies the host environment, TLS routing and deployment lifecycle around this runtime.',
  },
  {
    slug: 'server', name: 'Ajo Server', role: 'The host', number: '04',
    description: 'Deploy, run and operate your applications on your own host.',
    detail: 'An Alpine Linux host image brings together nginx, TLS, rootless Podman and an administration App. Deploy a named application version from your project, observe its result and keep the previous image available for rollback.',
    features: ['An Alpine host with rootless App containers', 'Administration, live host data and typed operations', 'App-scoped token or SSH deployment'],
    source: github + 'ajo-server',
    code: `# In an App with a compiled artifact and Containerfile:\npnpm add -D ajo-kit-server@0.1.1\n\npnpm exec kit deploy https://panel.example.com \\\n  --token /private/deployment-token`,
    next: 'Keep App configuration and credentials on the host. Source, build tools and the production runtime each have a clear job.',
  },
]

export const guides: Guide[] = [
  {
    slug: 'getting-started', title: 'Your first route', category: 'Start here',
    description: 'Create an Ajo Kit application, run it locally and prepare it for the engine.',
    source: github + 'ajo-kit/blob/main/packages/ajo-kit/README.md',
    sections: [
      { id: 'install', title: 'Start with a project', paragraphs: ['Use Node 22.18 or newer for development. Create an empty directory and add the UI library, framework and build tools. These tools build the App; the Ajo Engine runs it in production.'], code: { label: 'Terminal', text: 'mkdir hello-ajo\ncd hello-ajo\npnpm init\npnpm add ajo@0.1.35 ajo-kit@0.3.2\npnpm add -D vite@8.0.16 typescript@6.0.3 @types/node@25.9.3' } },
      { id: 'configure', title: 'Connect Vite and JSX', paragraphs: ['Set "type": "module" in package.json. Kit discovers routes and handles the server and client build.'], code: { label: 'vite.config.ts', text: `import { defineConfig } from 'vite'\nimport { kit } from 'ajo-kit/vite'\n\nexport default defineConfig({\n  plugins: [...kit()],\n  optimizeDeps: { exclude: ['ajo-kit/client'] },\n})` } },
      { id: 'types', title: 'Add the TypeScript configuration', paragraphs: ['The JSX settings tell Vite 8 and TypeScript to use Ajo. Import the framework from its public ajo-kit package.'], code: { label: 'tsconfig.json', text: `{\n  "compilerOptions": {\n    "target": "ESNext",\n    "lib": ["ESNext", "DOM"],\n    "module": "ESNext",\n    "moduleResolution": "bundler",\n    "jsx": "react-jsx",\n    "jsxImportSource": "ajo",\n    "strict": true,\n    "skipLibCheck": true,\n    "noEmit": true\n  }\n}` } },
      { id: 'document', title: 'Give the page a document', paragraphs: ['Kit fills the head, route data and rendered HTML slots. The Vite plugin provides the client entry.'], code: { label: 'index.html', text: `<!DOCTYPE html>\n<html lang="en">\n<head>\n  <meta charset="UTF-8">\n  <meta name="viewport" content="width=device-width, initial-scale=1.0">\n  <!-- ssr:head -->\n</head>\n<body>\n  <!-- ssr:data -->\n  <div id="root"><!-- ssr:root --></div>\n  <script src="/src/client" type="module"></script>\n</body>\n</html>` } },
      { id: 'page', title: 'Write a page', paragraphs: ['Create src/page.tsx. Its location makes it the / route. A plain function is enough when the view has no local state.'], code: { label: 'src/page.tsx', text: `export default () => (\n  <main>\n    <h1>Hello, Ajo.</h1>\n    <p>Your first route is ready.</p>\n  </main>\n)` } },
      { id: 'run', title: 'Run and build', paragraphs: ['The dev command starts a local Vite application. Build writes the server graph, client assets and compiler descriptor to .ajo/. Without a compiler, it prints the next command to run.'], code: { label: 'Terminal', text: 'pnpm exec kit dev\n\n# In another terminal, or after stopping dev:\npnpm exec kit build' }, links: [{ label: 'Add loaders and actions', href: '/docs/kit' }, { label: 'Seal and run the artifact', href: '/docs/engine' }] },
    ],
  },
  {
    slug: 'ajo', title: 'Interfaces with Ajo', category: 'Interface', description: 'Plain functions, generator components and explicit local state.', source: github + 'ajo/blob/main/LLMs.md',
    sections: [
      { id: 'views', title: 'A view is a function', paragraphs: ['Stateless components receive arguments and return JSX. Use class for CSS classes, string values for inline styles, and set: for DOM properties and event handlers.'], code: { label: 'Greeting.tsx', text: `export const Greeting = ({ name }: { name: string }) => (\n  <p class="greeting">Hello, {name}.</p>\n)` } },
      { id: 'state', title: 'State lives before the loop', paragraphs: ['A generator body starts once. Values declared before the rendering loop persist. this.next() advances the generator and updates the view.'], code: { label: 'Counter.tsx', text: technologies[0].code } },
      { id: 'args', title: 'Read fresh arguments', paragraphs: ['Use for…of this when each render needs current arguments. Give list items stable keys so their component identity follows the data.'], code: { label: 'Stepper.tsx', text: `import type { Stateful } from 'ajo'\n\nexport const Stepper: Stateful<{ step: number }> = function* () {\n  let count = 0\n  for (const { step } of this) yield (\n    <button set:onclick={() => this.next(() => count += step)}>\n      {count} · add {step}\n    </button>\n  )\n}` } },
      { id: 'cleanup', title: 'Keep cleanup with the component', paragraphs: ['Attach listeners and requests to this.signal, which aborts when the component ends. Guard browser-only work during server rendering. A reusable clove shares this same host lifecycle.'], code: { label: 'Inside a stateful component', text: `if (typeof document !== 'undefined' && this.nodeType === 1) {\n  document.addEventListener('keydown', onKey, {\n    signal: this.signal,\n  })\n}` }, links: [{ label: 'Reusable cloves', href: '/docs/cloves' }, { label: 'UI components', href: '/docs/ui' }] },
    ],
  },
  {
    slug: 'kit', title: 'Routes and server data', category: 'Application', description: 'Connect pages, nested layouts, loaders and form actions.', source: github + 'ajo-kit/blob/main/packages/ajo-kit/README.md',
    sections: [
      { id: 'routes', title: 'A route follows its files', paragraphs: ['page.tsx renders a route. layout.tsx wraps a branch and its descendants. A colocated handler.ts owns server loaders, actions and API handlers; wares.ts applies middleware to a subtree.'], code: { label: 'Project structure', text: 'src/\n  layout.tsx             # Shared layout\n  page.tsx               # /\n  hello/\n    page.tsx             # /hello\n    handler.ts           # Server data\n  posts/[id]/page.tsx    # /posts/:id' } },
      { id: 'loaders', title: 'Read durable data on the server', paragraphs: ['Export page() to supply args.data. A layout loader contributes shared data; parent() reads merged ancestor loader results. Components render the server result instead of maintaining a second copy.'], code: { label: 'A loader and its page', text: technologies[1].code } },
      { id: 'actions', title: 'Give writes an action', paragraphs: ['Actions are POST requests on a route. Validate and authorize input on the server, then await the durable write. The action helper submits forms and exposes loading and errors.'], code: { label: 'A form component', text: `import type { Stateful } from 'ajo'\nimport { action } from 'ajo-kit/client'\n\nconst Form: Stateful = function* () {\n  const save = action<{ ok: boolean }>('save')\n  while (true) yield (\n    <form method="post" set:onsubmit={save.submit}>\n      <label>Title <input name="title" required /></label>\n      <button disabled={save.loading}>Save</button>\n      {save.error && <p role="alert">{save.error.message}</p>}\n    </form>\n  )\n}` } },
      { id: 'metadata', title: 'Set page metadata', paragraphs: ['A head() loader supplies title, meta and link values. Kit merges ancestor and page metadata in the server response and on client navigation.'], code: { label: 'handler.ts', text: `export function head() {\n  return {\n    title: 'Hello · My App',\n    meta: [{ name: 'description', content: 'A little introduction.' }],\n  }\n}` }, links: [{ label: 'Database and live updates', href: '/docs/data' }, { label: 'Authentication', href: '/docs/auth' }] },
    ],
  },
  {
    slug: 'data', title: 'Data that stays in sync', category: 'Application', description: 'SQLite migrations, transactions and topic-based live updates.', source: github + 'ajo-kit/blob/main/packages/ajo-kit/README.md#database-and-migrations',
    sections: [
      { id: 'sqlite', title: 'SQLite through Kysely', paragraphs: ['ajo-kit/database exposes connect(), db(), close() and Kysely’s SQL tools. Keep reads explicit and bounded. Use a transaction for a logical write that changes several rows.'], code: { label: 'src/data.ts', text: `import { connect, db as database } from 'ajo-kit/database'\n\ntype Data = { notes: { id: number; text: string } }\nconnect(process.env.DATABASE_PATH ?? 'app.sqlite')\nexport const db = () => database<Data>()` } },
      { id: 'migrations', title: 'Evolve the schema deliberately', paragraphs: ['Every migration exports up() and down(). Each project or plugin owns a contiguous sequence starting at 0001. Qualified identities share one history, lock and transaction boundary.'], code: { label: 'Terminal', text: 'pnpm exec kit migrate create notes\npnpm exec kit migrate up\npnpm exec kit migrate status\n# Revert the most recently executed migration:\npnpm exec kit migrate down' } },
      { id: 'topics', title: 'Track what a loader reads', paragraphs: ['A loader tracks each topic it depends on. After a durable write commits, an action emits the changed topics. Active routes revalidate over SSE and receive a complete route payload. For API handlers and other server work, use emit() from ajo-kit/server.'], code: { label: 'The read and write boundary', text: `// In a loader, before reading notes:\nreq.track?.('notes')\n\n// In an action, after the write commits:\naction.emit('notes')` } },
      { id: 'production', title: 'Give on-disk data a home', paragraphs: ['Declare a filesystem root in package.json, create that writable directory, and set AJO_DATA=/ajo/data. DATABASE_PATH is relative to it. An in-memory SQLite database does not need a filesystem grant.', 'Topics and SSE fanout live in one process. Multiple processes require shared coordination. Persistent SQLite also needs an operational backup and restore plan.'], code: { label: 'package.json', text: `{\n  "kit": {\n    "engine": {\n      "fs": { "roots": ["/ajo/data"] }\n    }\n  }\n}` } },
    ],
  },
  {
    slug: 'auth', title: 'Authentication and access', category: 'Ecosystem', description: 'Sessions, CSRF protection, guards and scoped API tokens.', source: github + 'ajo-kit/blob/main/packages/ajo-kit-auth/README.md',
    sections: [
      { id: 'install', title: 'Install and configure auth', paragraphs: ['Configure the database accessor once, run the auth migrations and register root middleware.'], code: { label: 'Terminal', text: 'pnpm add ajo-kit-auth@0.6.1\npnpm exec kit migrate up' } },
      { id: 'identity', title: 'Attach the request identity', paragraphs: ['Session middleware populates req.user. Explicit bearer credentials authenticate /api/* and take precedence over cookies there. Unsafe cookie-authenticated writes use CSRF protection.'], code: { label: 'src/wares.ts', text: `import { configure, wares } from 'ajo-kit-auth'\nimport { db } from '/src/data'\n\nconfigure(() => db())\nexport default [wares.session(), wares.csrf]` } },
      { id: 'authorize', title: 'Authorize the resource', paragraphs: ['protect() redirects guests. authorize(req, ...abilities) checks global authority. For an exact App or other subject, admit() also checks the scoped token and current account or team grants. Applications still own query filtering; authentication does not grant access to every row.'], code: { label: 'Inside an API handler', text: `import { admit } from 'ajo-kit-auth'\n\nawait admit(req, 'app:journal', 'apps:deploy')` } },
      { id: 'environment', title: 'Configure production secrets', paragraphs: ['Set APP_URL to the trusted public origin. APP_SECRET needs at least 32 random characters from your secret manager for verification links. Keep secrets in the host environment, outside source and build contexts. Production refuses missing, weak or sample secrets. Session and API token plaintext is not stored in the database.'] },
    ],
  },
  {
    slug: 'mail', title: 'Mail with a clear boundary', category: 'Ecosystem', description: 'Validated messages, HTTP delivery and a development mailbox.', source: github + 'ajo-kit/blob/main/packages/ajo-kit-mail/README.md',
    sections: [
      { id: 'install', title: 'Choose a transport', paragraphs: ['Mail validates every message, bounds concurrency and enforces a delivery deadline. Use the HTTP provider transport in an engine App, or capture for development.'], code: { label: 'Terminal', text: 'pnpm add ajo-kit-mail@0.3.0' } },
      { id: 'capture', title: 'Capture messages locally', paragraphs: ['configure() connects the transport to this package and Kit’s mail seam. The bounded in-memory capture transport is refused in production.'], code: { label: 'Development setup', text: `import { configure, send } from 'ajo-kit-mail'\nimport { capture } from 'ajo-kit-mail/capture'\n\nconst mailbox = capture()\nconfigure({ transport: mailbox, from: 'hello@example.com' })\nawait send({\n  to: 'reader@example.com',\n  subject: 'Your first message',\n  text: 'Hello from Ajo.',\n})` } },
      { id: 'provider', title: 'Map an HTTP provider', paragraphs: ['The HTTP transport uses fetch and maps a validated envelope into your provider’s JSON schema. Keep credentials in a server-side environment accessor. The optional nodemailer SMTP transport is a Node-host integration; do not include it in the engine’s production graph.'], code: { label: 'Provider transport · implement the credential accessor', text: `import { http } from 'ajo-kit-mail/http'\n\nconst transport = http({\n  url: 'https://api.provider.example/send',\n  headers: () => ({ Authorization: readProviderAuthorization() }),\n  body: mail => ({\n    from: mail.from.address, to: mail.to.address,\n    subject: mail.subject, text: mail.text,\n  }),\n})` } },
      { id: 'outcomes', title: 'Handle delivery outcomes', paragraphs: ['Each delivery makes one attempt. send() throws a sanitized error; deliver() returns an outcome for code that decides whether to retry. An idempotency key is forwarded to providers that support one.'] },
    ],
  },
  {
    slug: 'cloves', title: 'Reusable component behavior', category: 'Ecosystem', description: 'Small behaviors that share the Ajo component lifecycle.', source: github + 'ajo-kit/blob/main/packages/ajo-cloves/README.md',
    sections: [
      { id: 'idea', title: 'An ordinary function', paragraphs: ['A clove takes the host and returns a stable live view of one concern. It uses host.next() to update and host.signal to clean up. There is no ordering rule or separate lifecycle registry.'], code: { label: 'Terminal', text: 'pnpm add ajo-cloves@0.1.2' } },
      { id: 'compose', title: 'Compose only what you need', paragraphs: ['Cloves include controlled state, dismissal, roving keyboard focus, timers, media queries and observers. DOM work stays inert during SSR. A disclosure can reuse state behavior while keeping its own markup.'], code: { label: 'Disclosure.tsx', text: `import type { Stateful } from 'ajo'\nimport { controlled } from 'ajo-cloves'\n\nconst Disclosure: Stateful = function* () {\n  const open = controlled(this, { fallback: false })\n  while (true) yield (\n    <>\n      <button\n        aria-expanded={open.value ? 'true' : 'false'}\n        set:onclick={() => open.set(!open.value)}\n      >Details</button>\n      {open.value && <p>A little more context.</p>}\n    </>\n  )\n}` } },
      { id: 'level', title: 'Choose the right level', paragraphs: ['Use cloves for custom reusable behavior. Use ajo-ui for complete unstyled component families, or Playa when you also want a theme.'], links: [{ label: 'Unstyled components', href: '/docs/ui' }, { label: 'The Playa theme', href: '/docs/playa' }] },
    ],
  },
  {
    slug: 'ui', title: 'Unstyled UI components', category: 'Ecosystem', description: 'Accessible component families with markup you can style.', source: github + 'ajo-kit/blob/main/packages/ajo-ui/README.md',
    sections: [
      { id: 'install', title: 'Start with a family', paragraphs: ['ajo-ui supplies semantic markup, ARIA relationships and keyboard behavior. Components expose stable data-slot and state attributes for your CSS.'], code: { label: 'Terminal', text: 'pnpm add ajo-ui@0.1.2' } },
      { id: 'tabs', title: 'Compose a component', paragraphs: ['Tabs use a root, list, triggers and panels. Label the list and give each trigger and its panel the same value.'], code: { label: 'ProjectTabs.tsx', text: `import { Tabs, TabsContent, TabsList, TabsTrigger } from 'ajo-ui/tabs'\n\nexport default () => (\n  <Tabs defaultValue="overview">\n    <TabsList aria-label="Project">\n      <TabsTrigger value="overview">Overview</TabsTrigger>\n      <TabsTrigger value="activity">Activity</TabsTrigger>\n    </TabsList>\n    <TabsContent value="overview">Project overview.</TabsContent>\n    <TabsContent value="activity">Recent activity.</TabsContent>\n  </Tabs>\n)` } },
      { id: 'styling', title: 'Keep your visual language', paragraphs: ['Style component slots through classes, state attributes or family class maps. Controlled and uncontrolled props pair value/defaultValue/onValueChange, open/defaultOpen/onOpenChange or checked/defaultChecked/onCheckedChange.', 'The catalog includes dialogs, menus, inputs, calendars, tables and virtual lists. Family declarations document the available arguments.'], links: [{ label: 'Use the Playa theme', href: '/docs/playa' }] },
    ],
  },
  {
    slug: 'playa', title: 'The Playa theme', category: 'Ecosystem', description: 'Themed components and a build-time UnoCSS preset.', source: github + 'ajo-kit/blob/main/packages/ajo-ui-playa/README.md',
    sections: [
      { id: 'install', title: 'Add components and the preset', paragraphs: ['Playa combines component families with design tokens, icons and UnoCSS recipes. Its UnoCSS peer is exact: use 66.7.2.'], code: { label: 'Terminal', text: 'pnpm add ajo-ui-playa@0.1.2\npnpm add -D unocss@66.7.2' } },
      { id: 'preset', title: 'Enable Playa at build time', paragraphs: ['Import playa() from the package root. Keep application shortcuts and dynamic icon safelists in your own config.'], code: { label: 'uno.config.ts', text: `import { defineConfig } from 'unocss'\nimport { playa } from 'ajo-ui-playa'\n\nexport default defineConfig({ presets: [playa()] })` } },
      { id: 'vite', title: 'Load styles before hydration', paragraphs: ['Add the UnoCSS plugin, then import virtual:uno.css from the root layout. This makes the same stylesheet available during local development and the production build. Imported Playa families carry the UnoCSS discovery marker.'], code: { label: 'vite.config.ts', text: `import { defineConfig } from 'vite'\nimport { kit } from 'ajo-kit/vite'\nimport unocss from 'unocss/vite'\n\nexport default defineConfig({\n  plugins: [...kit(), unocss()],\n  optimizeDeps: { exclude: ['ajo-kit/client'] },\n})` } },
      { id: 'stylesheet', title: 'Import the stylesheet', paragraphs: ['The root layout owns the generated CSS. Put your own application stylesheet after it if you want to customize the theme.'], code: { label: 'src/layout.tsx', text: `import 'virtual:uno.css'\nimport type { LayoutArgs } from 'ajo-kit'\n\nexport default ({ children }: LayoutArgs) => children` } },
      { id: 'components', title: 'Import an explicit family', paragraphs: ['Runtime components use subpaths. A Button can render a real anchor so navigation keeps native link semantics. This website uses Playa for its actions.'], code: { label: 'ReadDocs.tsx', text: `import Button from 'ajo-ui-playa/button'\n\nexport default () => (\n  <Button as="a" href="/docs" variant="outline">\n    Read the docs\n  </Button>\n)` } },
    ],
  },
  {
    slug: 'engine', title: 'Build, seal and run', category: 'Production', description: 'From Kit’s staging tree to the Ajo Engine production runtime.', source: github + 'ajo-js/blob/main/docs/artifact.md',
    sections: [
      { id: 'pair', title: 'Use a matching pair', paragraphs: ['The compiler prepares bytecode; the engine executes it. Use both from one verified release and check the engine pin. A different bytecode contract requires resealing.', 'The current native release is verified on Linux x64 with Alpine/musl and the Freedesktop glibc runtime. Check the package platform matrix before choosing a build host. The engine is a focused Kit runtime, not a general-purpose Node replacement.'], links: [{ label: 'Runtime package and platform matrix', href: github + 'ajo-js/tree/main/packages/ajo-engine' }] },
      { id: 'install', title: 'Install the native pair', paragraphs: ['On a verified Linux x64 build host, install the same exact version of the runtime and compiler. These npm packages contain the executables directly; installation does not build or download another runtime. Use engine-strict=true with pnpm to enforce the platform restriction. Install in a separate toolchain directory so its npm lockfile stays separate from the App’s pnpm lockfile; UI development does not need these native tools.'], code: { label: 'Terminal · Linux x64 toolchain', text: 'mkdir -p /path/to/ajo-toolchain\ncd /path/to/ajo-toolchain\nnpm install --save-dev --save-exact ajo-engine@0.1.0 ajo-engine-compiler@0.1.0' } },
      { id: 'stage', title: 'Stage the application', paragraphs: ['Kit writes the closed server graph, migrations, client assets and compiler.json into .ajo/. The build rejects Node builtins and imports outside the engine production graph.'], code: { label: 'Terminal', text: 'cd /path/to/your-app\npnpm exec kit build' } },
      { id: 'seal', title: 'Seal with the compiler', paragraphs: ['Pass the compiler to build to produce dist/ajo. Its manifest records the engine pin, chunk hashes, client assets and capabilities. Source text is stripped by default.'], code: { label: 'Terminal', text: 'pnpm exec kit build --compiler /path/to/ajo-toolchain/node_modules/.bin/ajo-engine-compiler' } },
      { id: 'run', title: 'Run the artifact', paragraphs: ['Set APP_URL to the public origin and provide the App’s required environment. On-disk SQLite also needs a writable, declared data root. This website has no database.'], code: { label: 'Terminal · an App without a database', text: 'NODE_ENV=production HOST=127.0.0.1 PORT=8080 APP_URL=http://localhost:8080 \\\n  /path/to/ajo-toolchain/node_modules/.bin/ajo-engine dist/ajo' } },
      { id: 'authority', title: 'Make authority explicit', paragraphs: ['The descriptor carries module grants, filesystem roots and optional FIFO declarations. A module grant does not bypass a filesystem check. The engine refuses missing or mismatched artifacts and unavailable required capabilities.', 'Hashes establish consistency. Publisher authenticity and safe handling of untrusted artifacts remain separate operational responsibilities.'], links: [{ label: 'Persistent data configuration', href: '/docs/data#production' }, { label: 'Deploy to Ajo Server', href: '/docs/server' }] },
    ],
  },
  {
    slug: 'server', title: 'Deploy and operate', category: 'Production', description: 'Package an App and observe the host’s deployment result.', source: github + 'ajo-server/blob/main/packages/ajo-kit-server/README.md',
    sections: [
      { id: 'host', title: 'Prepare the host', paragraphs: ['Ajo Server supplies an Alpine image, nginx/TLS, rootless Podman and administration. DigitalOcean is the current image target. HostImage creation and App builds are separate operations.', 'The host tooling is experimental. Automated host replacement and complete off-host recovery are not a supported service yet. Choose a backup destination and rehearse restoration before relying on an App’s data.'], links: [{ label: 'Host operations guide', href: github + 'ajo-server/blob/main/docs/operations.md' }, { label: 'Roadmap and recovery scope', href: github + 'ajo-server/blob/main/docs/roadmap.md' }] },
      { id: 'runtime', title: 'Prepare the runtime and its notices', paragraphs: ['Compile the App first with the matching native pair from the engine guide. Copy the runtime and its ISC and third-party notices into the image inputs; preserve the notices in every redistributed image. Run these commands from the App directory.'], code: { label: 'Terminal', text: 'mkdir -p runtime/notices/licenses\ncp /path/to/ajo-toolchain/node_modules/ajo-engine/bin/ajo-engine runtime/ajo-engine\ncp /path/to/ajo-toolchain/node_modules/ajo-engine/LICENSE /path/to/ajo-toolchain/node_modules/ajo-engine/THIRD_PARTY.md runtime/notices/\ncp -R /path/to/ajo-toolchain/node_modules/ajo-engine/licenses/. runtime/notices/licenses/\nchmod 755 runtime/ajo-engine' }, links: [{ label: 'Install, seal and run with the native pair', href: '/docs/engine' }] },
      { id: 'image', title: 'Prepare a standalone App image', paragraphs: ['kit deploy does not run kit build. Include the complete sealed dist/ajo directory and assign it to the container user. The runtime notices are preserved under /usr/share/licenses/ajo-engine.'], code: { label: 'Containerfile', text: 'FROM scratch\nCOPY runtime/ajo-engine /bin/ajo-engine\nCOPY runtime/notices /usr/share/licenses/ajo-engine\nCOPY --chown=1000:1000 dist/ajo /app\nUSER 1000:1000\nENV NODE_ENV=production\nENV HOST=0.0.0.0\nENV PORT=8080\nEXPOSE 8080\nENTRYPOINT ["/bin/ajo-engine"]\nCMD ["/app"]' } },
      { id: 'configuration', title: 'Configure the App on its host', paragraphs: ['Prepare APP_URL and secrets before deployment. The App must listen on 0.0.0.0:8080 and return successful GET / for readiness. Keep credentials outside the build context.', 'An App-scoped deployment token requires current apps:deploy permission. Save its one-time value in an owner-only private file. The token is separate from a private preview’s access grant.'] },
      { id: 'deploy', title: 'Deploy from a named branch', paragraphs: ['Install the plugin in the App. Token mode needs Node, Git and Podman. SSH mode also needs SSH and a POSIX shell. main, master and production target production; staging targets staging; other named branches map to private previews.'], code: { label: 'Terminal', text: 'pnpm add -D ajo-kit-server@0.1.1\npnpm exec kit deploy --help\n\npnpm exec kit deploy https://panel.example.com \\\n  --token /private/deployment-token --name journal' } },
      { id: 'receipt', title: 'Wait for the host’s result', paragraphs: ['The CLI verifies the archive and prints a deployment ID. Success needs a terminal host receipt. Resume an interrupted observation with the same ID, App, branch and credential. A rollback after failed readiness is still a deployment failure.'], code: { label: 'Observe an existing deployment', text: 'pnpm exec kit deploy https://panel.example.com \\\n  --token /private/deployment-token --name journal --resume <id>' } },
    ],
  },
]

/** Search uses the same public text as each guide. */
export const documents = (): Document[] => guides.map(({ slug, title, category, description, sections }) => ({
  slug, title, category, description,
  search: [title, description, category, ...sections.flatMap(section => [section.title, ...section.paragraphs, section.code?.text ?? ''])].join(' ').toLowerCase(),
}))
