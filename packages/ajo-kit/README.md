# ajo-kit

Full-stack metaframework for [Ajo](https://github.com/cristianfalcone/ajo/tree/main/packages/ajo) with file-based routing, server handlers, form actions, middleware, migrations, and SSE route payload updates.

[LLMs.md](./LLMs.md) holds the rules for building an App with ajo-kit. It ships
with the package.

## Install

```bash
pnpm add ajo ajo-kit
pnpm add -D vite typescript @types/node
```

`ajo-kit` requires `ajo ^0.2.0`, `vite ^8.3.1`, and Node 22.18 or newer as
its development, build, test, and CLI host. Production applications execute
only on the ajo engine. `kit` loads TypeScript migrations and seeds through
Vite, so it does not need Node's built-in type stripping, which some Linux
distributions build Node without.

## Minimal Setup

### `package.json`

```json
{
  "type": "module",
  "scripts": {
    "dev": "kit dev",
    "build": "kit build"
  }
}
```

### `vite.config.ts`

```ts
import { defineConfig } from 'vite'
import { kit } from 'ajo-kit/vite'

export default defineConfig({
  plugins: [...kit()],
})
```

### `tsconfig.json`

```json
{
  "compilerOptions": {
    "target": "ESNext",
    "module": "ESNext",
    "moduleResolution": "bundler",
    "allowImportingTsExtensions": true,
    "isolatedModules": true,
    "noEmit": true,
    "jsx": "react-jsx",
    "jsxImportSource": "ajo",
    "strict": true,
    "paths": {
      "/src/*": ["./src/*"]
    }
  }
}
```

### `index.html`

```html
<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="UTF-8">
  <meta name="viewport" content="width=device-width, initial-scale=1.0">
  <!-- ssr:head -->
</head>
<body>
  <!-- ssr:data -->
  <div id="root"><!-- ssr:root --></div>
  <script src="/src/client" type="module"></script>
</body>
</html>
```

### `src/page.tsx`

```tsx
export default () => (
  <main>
    <h1>Welcome to ajo-kit</h1>
    <p>Edit <code>src/page.tsx</code> to get started.</p>
  </main>
)
```

## CLI

```bash
kit dev [-p 5173]
kit build

kit migrate up [-d ./database.sqlite]
kit migrate down [-d ./database.sqlite]
kit migrate status [-d ./database.sqlite]
kit migrate create <name>

kit seed [-d ./database.sqlite]
```

Run it as `pnpm kit <command>`. Every command takes `--json` and `--help`, and
`kit --version` prints the package version.

Defaults:

- database: `./database.sqlite`
- migrations folder: `db/migrations`
- seeds folder: `db/seeds`

Commands write their progress and results to stderr as lines marked `✓` (done),
`✗` (failed) or `○` (a step, or something pending), colored only when stderr is
a terminal, `NO_COLOR` is unset or empty and `TERM` is not `dumb`. A `next:`
line says what to do next. With `--json`, stdout carries exactly one JSON
document:

```json
{ "ok": true, "result": { "staged": ".ajo", "sealed": true, "artifact": "dist/ajo" }, "next": null }
{ "ok": false, "error": { "code": "usage", "message": "Unknown command: biuld" }, "next": "pnpm kit --help" }
```

The exit status is 0 on success and 1 on any failure. The `code` is the stable
part of a failure:

| Code | When |
|---|---|
| `usage` | Unknown command or option, a missing or extra argument, an invalid port |
| `not_a_project` | The working directory has no `package.json` that depends on `ajo-kit` |
| `plugin_failed` | A discovered plugin's commands failed to load |
| `build_failed` | Vite, a `kit.engine` declaration or the closed module graph rejected the build |
| `seal_failed` | `ajo-engine-compiler` failed |
| `migrate_failed` | A migration command failed; a failed migration is named in the message |
| `seed_failed` | A seed failed |
| `internal` | A bug; stderr carries the stack |

Plugin commands add their own codes. Results: `dev` returns `{ url }`, `build`
`{ staged, sealed, artifact }`, `migrate up`, `down` and `status` a list of
`{ name, status }` with `applied`, `rolled_back` or `pending`, `migrate create`
`{ file }` and `seed` the seeded file names.

`kit build` has one target: the ajo engine. It writes the closed server graph,
compiled migration registry, transformed client, and `compiler.json` descriptor to
`.ajo/`, then seals that staging tree into `dist/ajo` with the project's own
`ajo-engine-compiler`. The compiler and the engine are Linux x64 packages;
install the pair as exact optional dependencies, which pnpm skips on other
systems:

```bash
pnpm add --save-optional --save-exact ajo-engine ajo-engine-compiler
```

Without the compiler the build still stages `.ajo/`, succeeds and reports
`sealed: false`. Every build rejects Node builtins and other imports that
violate the engine's closed module graph.

The engine's `Intl` offers only `DateTimeFormat` and `RelativeTimeFormat`, and
there is no `navigator`. The build does not check for other uses; they fail when
the server code runs on the engine.

Apps that store SQLite databases on disk must declare their runtime data directory in `package.json`:

```json
{
  "kit": {
    "engine": {
      "fs": { "roots": ["/ajo/data"] }
    }
  }
}
```

Create that writable directory and run the engine with `AJO_DATA=/ajo/data`.
The data path must be inside a declared filesystem root; setting `AJO_DATA`
alone does not grant access. Use a relative `DATABASE_PATH` within that directory.

Server code that calls `fetch` needs network access, declared the same way:

```json
{
  "kit": {
    "engine": {
      "net": true
    }
  }
}
```

`net: true` grants the engine's `runtime:net`. `ajo-kit-mail` declares it for
its HTTP transport, so Apps that depend on it get it without their own flag.

## Routing

File-based routes:

```mermaid
flowchart LR
  root["src/page.tsx"] --> rootPath["/"]
  about["src/about/page.tsx"] --> aboutPath["/about"]
  blog["src/blog/[id]/page.tsx"] --> blogPath["/blog/:id"]
  docs["src/docs/[...]/page.tsx"] --> docsPath["/docs/*"]
  group["src/(app)/dashboard/page.tsx"] --> dashboard["/dashboard"]
```

When patterns overlap, a static segment wins over `[param]` and `[param]` over
`[...]`, for pages and API handlers alike. Pages and layouts receive decoded
`params`, with the catch-all as `*`, on the server, on the first client render
and after navigation.

Per-route files:

- `page.tsx`: page component
- `layout.tsx`: shared wrapper for a route branch
- `handler.ts`: server loaders/actions/api handlers
- `wares.ts`: middleware for that branch and descendants

`page.tsx` and `layout.tsx` modules can export `pending = true` to receive
`loading=true` while client navigation waits for route data. The page wins
first; otherwise the innermost pending layout handles it.

## Server Handlers

`handler.ts` supports:

```ts
import type { ActionContext, Request, Response } from 'ajo-kit'
import { send } from 'ajo-kit/server'
import type { Head } from 'ajo-kit'

export async function layout(req: Request, parent: () => Promise<Record<string, unknown>>) {
  return {}
}

export async function page(req: Request, parent: () => Promise<Record<string, unknown>>) {
  return {}
}

export async function head(req: Request, parent: () => Promise<Record<string, unknown>>): Promise<Head> {
  return { title: 'My page' }
}

export const actions = {
  async save(req: Request, res: Response, action: ActionContext) {
    action.emit('records')
    return { ok: true }
  }
}

export default {
  async get(req: Request, res: Response) {
    send(res, 200, { ok: true })
  }
}
```

Notes:

- `default` maps HTTP methods to `/api/<route>`.
- API handlers in `default` must write/send the HTTP response.
- `actions` are invoked by `POST /current-route?/actionName`.
- action `"default"` is used when no `?/name` is provided.
- an action reads a JSON body, or the `application/x-www-form-urlencoded` body
  of a form posted without JavaScript as flat string fields (the last value of a
  repeated name wins), up to 100 KiB, into `req.body`. A native post answers with
  a redirect to the action's `redirect` or the current route. API handlers get
  only JSON bodies parsed and read any other body with `req.read(limit)`.
- actions receive an explicit third-argument context; `action.emit()` both
  broadcasts changed topics and includes them in that action's JSON response.
- layout loaders run in parallel, and `parent()` waits for the loaders above
  and resolves their merged data. The page loader starts after every layout
  loader has finished, and `head()` runs after all loaders; its second
  argument resolves the data of the loader in the same `handler.ts`.

## Actions from Client

```tsx
import { action } from 'ajo-kit/client'

const Page = function* () {
  const form = action<{ ok: boolean }>('save')

  while (true) {
    yield (
      <form set:onsubmit={form.submit}>
        <input name="title" />
        <button disabled={form.loading}>Save</button>
        {form.error && <p>{form.error.message}</p>}
      </form>
    )
  }
}
```

You can also trigger programmatically:

```ts
await form.invoke({ title: 'Hello' })
```

If an action returns `{ redirect: '/path' }`, client navigation is triggered automatically.
Successful non-redirect actions dispatch `ajo:action` with returned JSON detail.

## Middleware

`wares.ts` exports one middleware or an array:

```ts
import type { Middleware } from 'ajo-kit'

const log: Middleware = (req, _res, next) => {
  console.log(req.method, req.originalUrl)
  next()
}

export default log
```

Middlewares are collected from route ancestors and applied to both page and API handlers.

The root `src/wares.ts` module may also export one production bootstrap hook:

```ts
import type { Bootstrap, Middleware } from 'ajo-kit'
import type { DB } from '/src/data/types'

export const bootstrap: Bootstrap<DB> = async ({ db }) => {
  // Migrations are complete. Perform idempotent application setup here.
}

export default [] satisfies Middleware[]
```

The exact type is:

```ts
type Bootstrap<Database = any> = (context: { db: Kysely<Database> }) => Promise<void>
```

The Ajo engine loads this named export through the existing root wares registry,
awaits it after its compiled migrations, then calls `create()` and opens the
listener. A rejection is fatal and closes the engine database.

This is an engine-only production hook. `kit migrate` remains available for
development and operations, while a sealed engine artifact runs its compiled
migrations before invoking the hook.

## SSE Topics (Live Updates)

Track topics in loaders, then emit from server code after mutations:

```ts
// src/chat/handler.ts
export async function page(req) {
  req.track?.('messages')
  return { messages: [] }
}

export const actions = {
  async create(req, res, action) {
    // write to DB...
    action.emit('messages')
    return { ok: true }
  }
}
```

The runtime opens SSE only when the resolved route tracked at least one topic,
revalidates affected routes, and replaces the active route payload when tracked
topics change. Each time the stream opens or reopens, the route revalidates once
(a 304 when nothing changed), so a change made between the page's load and its
subscription still arrives. One process accepts at most 128 live streams and at
most 8 per session, bearer token, attached user, or anonymous client address;
excess connections receive `503` or `429` without an SSE upgrade.

## Request timing

Set `AJO_TIMING=1` while measuring route requests:

```sh
AJO_TIMING=1 pnpm dev
```

Each page or route JSON response then carries a `Server-Timing` header with
`total`, `loader`, and `render` durations in milliseconds, and the process logs
one line with the method, URL, status, cache result, durations, and body bytes.
An empty value, `0`, `false`, or `off` leaves timing off. The engine artifact
accepts `AJO_TIMING` as an optional variable. Route JSON answers name their
cache result in `X-Ajo-Cache` (`miss`, `revalidated`, or `fresh`) whether or
not timing is on.

## Route cache and its scope

The client keeps a small in-memory cache of route payloads (50 entries, 5
minute TTL) and revalidates with `X-Have`, so an unchanged route costs a 304
instead of a payload. Login and logout are SPA navigations, and no reload clears
that cache, so every entry is partitioned by a **scope**: an opaque label the
server derives per request from whichever credential your auth middleware
attached (`req.token`, `req.session`, `req.user`, else `anon`), hashed with its
keyspace so ids from different tables cannot collide. Set `req.scope` in a
middleware to decide the partition yourself.

The scope travels in the SSR document, in route JSON, and in live messages.
The client caches only under the scope the payload was computed for, drops the
previous partition when the identity changes, and presents the scope alongside
its freshness material: the server's fast 304 confirms a hash only for the
identity that cached it. Without a scope nothing is cached at all: guessing
wrong would mean showing one person another person's data, so it fails closed.

## Database and Migrations

`ajo-kit/database` exports:

- `connect(path?)`
- `db<T>()`
- `close()`
- `sql` and Kysely types

SSE topic versions, active connections, and update fanout are stored in process
memory. Multi-process deployments require shared topic coordination and
fanout. Store SQLite database files on persistent local disk.

The Ajo engine requires `APP_URL`, the public `http` or `https` origin: it
refuses to start without it and answers `421` to a request whose `Host` does
not match it. When the host supplies the managed origins manifest through
`AJO_ORIGINS_FILE`, only the Hosts listed in that manifest are admitted.

In production with an `https` `APP_URL`, every response, static assets
included, carries `Strict-Transport-Security: max-age=31536000`. The header
omits `includeSubDomains`, so visiting one App never forces HTTPS on its
subdomains before their own certificates exist; each App sends its own header.

`db()` connects on first use to `DATABASE_PATH`, or `./database.sqlite` when it
is unset, so Apps call `connect(path)` only to choose another path. The Ajo
engine accepts `:memory:` or a file path, which it joins beneath the runtime
application data root after dropping `.` and empty segments; the engine refuses
`..` segments and paths outside its declared roots.

Both faces open SQLite files in WAL mode with foreign keys on and a 5 second
busy timeout. The Node face uses `synchronous = NORMAL`; the engine uses
`synchronous = FULL`, so a committed transaction survives power loss, and keeps
SQLite's temporary storage in memory.

`kit migrate` composes:

- app migrations in `db/migrations`
- plugin migrations discovered from installed `ajo-*` packages that expose `package.json#kit.migrations`

Each migration provider uses a contiguous sequence beginning at `0001`, so a
plugin and the app may both define `0001_initial`. Stored identities use
`plugin/<package>/<name>` and `project/<name>` in one SQLite history and lock.

Every migration is an ES module (`.ts`, `.mts`, `.js` or `.mjs`; a numbered
CommonJS file is an error) that exports `up()` and `down()`. Each migration
applies on its own, since SQLite DDL does not run inside one Kysely
transaction: a failure leaves the earlier migrations applied. `migrate down` rolls back the
latest executed migration across all providers. `migrate status` rejects
history entries whose migration is unavailable.

`kit seed` runs sorted `db/seeds/*.ts` files that export:

```ts
export async function seed(db) {
  // ...
}
```

## Validation

`ajo-kit/validate` re-exports common Valibot helpers and provides `parse(schema, data)`, which throws `Invalid` with field-level details.
Use `strictObject(entries)` to reject extra keys, `regex(pattern)` to constrain a string,
and `safeParse(schema, data)` to inspect the result without throwing.

## Plugin Discovery

Installed packages named `ajo-*` (except `ajo-kit`) with a `kit` block in `package.json` are auto-discovered:

```json
{
  "kit": {
    "serverOnly": true,
    "migrations": "./migrations/",
    "commands": "./src/commands.ts"
  }
}
```

This enables:

- server-only import protection in Vite
- automatic migration loading
- CLI command extension via `register(cli)`
- engine descriptor configuration through `kit.engine`

The `commands` module exports `register(cli)`, which adds commands with
`cli.command(usage, command)`. `usage` is the command's words followed by
`<required>` and `[optional]` arguments; options use the `node:util`
`parseArgs` types:

```ts
export function register(cli) {
  cli.command('greet <name>', {
    describe: 'Greet someone',
    options: { loud: { type: 'boolean', describe: 'Shout' } },
    async action({ args: [name], options, report }) {
      report(`○ greeting ${name}`)
      if (name === 'nobody') throw Object.assign(new Error('Nobody to greet'), { code: 'name_invalid', next: 'pnpm kit greet <name>' })
      return { result: { greeting: options.loud ? `HELLO ${name}` : `hello ${name}` }, next: 'pnpm kit greet someone-else' }
    },
  })
}
```

An action returns `{ result, next }` or throws an `Error` with a snake_case
`code` and a `next` step; kit prints both through its output contract, and any
other error is `internal`. Progress goes through `report(line)`. While a
command runs, kit sends what it writes through `process.stdout` to stderr, so
stdout holds only the document; a child process must not inherit stdout. A
module that fails to load or to register is `plugin_failed`.

In the App's `package.json`, kit reads `kit.engine` and ignores every other
`kit` key: each belongs to the plugin that declares it.

A plugin's `kit.engine` block uses the same `env`, `fs`, `ipc` and `net` shape as the
App's block. Builds include installed plugins from dependencies and
devDependencies, validate each declaration, and combine their requirements
with the App's. Shared entries appear once; a variable required by any
contributor is required in the final descriptor, which lists only required
variables (optional ones are build inputs). Entries remain sorted, and
malformed or duplicate entries within one declaration fail the build with the
plugin's name.

For example, `ajo-kit-server` declares the optional `AJO_ORIGINS_FILE` variable
and the `/ajo/origin` filesystem root. The host provides that directory as a
read-only mount, including when the App has no custom domains. Builds with
both declarations pass the engine's file reader to the origin check; Apps
without this integration keep their existing descriptor and never load
`runtime:fs` for it. To run a platform artifact directly on the engine, provide
the same directory mount.

## Public Entry Points

| Import | API |
|---|---|
| `ajo-kit` | Route types, HTTP errors, request helpers, navigation, and formatting |
| `ajo-kit/server` | Server runtime, `send()`, and `emit()` |
| `ajo-kit/client` | Client boot and `action()` |
| `ajo-kit/validate` | Valibot helpers and `parse()` |
| `ajo-kit/database` | SQLite, Kysely, and database lifecycle |
| `ajo-kit/platform` | `env()` and the hashing, random, base64url, and signature helpers, with one face per host |
| `ajo-kit/vite` | Vite plugin and its options |
| `ajo-kit/node` | Programmatic Node host utilities for development, engine builds, and tests |
| `ajo-kit/engine` | Engine startup, imported by the entry `kit build` generates |

Read configuration with `env()` from `ajo-kit/platform`; the engine has no
`process`:

```ts
import { env } from 'ajo-kit/platform'

const from = env('MAIL_FROM')
```

## Core API

```ts
import {
  Denied,
  Failure,
  Forbidden,
  Invalid,
  Missing,
  ajax,
  api,
  date,
  ip,
  lines,
  locale,
  navigate,
  origin,
  production,
  requestOrigin,
} from 'ajo-kit'
import type {
  Action,
  ActionContext,
  Entry,
  Fields,
  Head,
  Issue,
  LayoutArgs,
  Middleware,
  PageArgs,
  Parent,
  Request,
  Response,
  User,
} from 'ajo-kit'
```

`Failure` carries an HTTP status. `Missing`, `Forbidden`, `Denied`, and
`Invalid` represent 404, 403, 401, and 400 responses. Any other thrown value
answers with its numeric `status` when that is 400 to 599, otherwise 500.

`ajax()` and `api()` classify requests. `ip()` resolves the client address, and
`origin(req)` resolves the canonical application origin from `APP_URL` in
production, for links that intentionally use that address. `requestOrigin(req)`
resolves the current request origin; with a managed origins manifest it accepts
only the direct request host listed by the host. Use it when a request or form
must stay on the current alias. Adding aliases does not redirect requests or
share browser cookies, sessions, or passkey registrations between origins.
`navigate()` performs client navigation, `date()` formats ISO timestamps in
the frozen SSR `locale` (`en-US`), and `production()` is true when `NODE_ENV`
is `production`.

`lines(response)` iterates UTF-8 lines from a fetch response as bytes arrive.
It splits on LF, preserves empty lines and carriage returns, and yields a final
unterminated line. Malformed UTF-8 throws. On the engine, request `stream: true`
to start at the headers and set `maxBody` to bound the total bytes. Node fetch
bodies stream by default.

## Server API

```ts
import { emit, send } from 'ajo-kit/server'

send(res, 200, { ok: true })
emit('posts:list')
```

`send()` writes an API response. The server-level `emit()` is the broadcast
path for API handlers, loaders, and other process-level work: it accepts one
topic or an array, increments topic versions, and revalidates active routes
that track them. It never adds topics to an action response. Route actions use
their explicit `action.emit()` context instead. Emit after durable writes
commit on either path.

## Head

Route `head()` loaders return `Head`. Ancestor and page values are merged for
SSR and client navigation: a later title wins, and a later meta with the same
`name` or `property`, or a link with the same `rel`, replaces the earlier one.
A route keeps one link per `rel`, so a page overrides an ancestor's canonical
or icon link.

```ts
type Head = {
  title?: string
  meta?: (
    | { name: string; content: string }
    | { property: string; content: string }
  )[]
  link?: { rel: string; href: string; [key: string]: string | undefined }[]
}
```

The server renders these tags, escaped, between two comments at the
`<!-- ssr:head -->` slot. Client navigation replaces only that range, so a tag
the next route omits is removed and template tags around the slot are never
touched. The document takes the first `<title>`: a template title placed after
the slot is the fallback for routes without one.

## Vite API

```ts
import { kit } from 'ajo-kit/vite'
import type { Options } from 'ajo-kit/vite'
import { defineConfig } from 'vite'

const options: Options = {
  guard: [/\/src\/data\//],
  css: ['virtual:uno.css'],
}

export default defineConfig({
  plugins: [...kit(options)],
})
```

`kit()` configures routes, handlers, the `/src/client` alias, server-only guards, HMR, CSS
entries, and the engine SSR graph, and keeps the client entry out of dependency
pre-bundling. Custom `guard` patterns extend the default client graph protection.

`css` entries load before application hydration. JSX compiles through the
`tsconfig.json` settings above. For `.jsx` files, or a project without a
tsconfig, set `oxc: { jsx: { importSource: 'ajo' } }` in `vite.config.ts`.

## Node Host API

```ts
import { build, dev, listen } from 'ajo-kit/node'
import type { Options } from 'ajo-kit/node'

const options: Options = {
  hmr: { overlay: false },
}

await listen(await dev(options), 5173, { strict: true })
```

`dev()` returns a Node request listener that runs Vite's middleware before the
kit handler, and `build()` stages the engine artifact inputs and descriptor in
`.ajo/`, printing only Vite's warnings and errors. `listen()` serves a request
listener for Node-hosted development or test applications, resolves the port it
bound (the next free one unless `strict` is set) and prints nothing. The
`default` condition faces for `ajo-kit/platform` and `ajo-kit/database` are
likewise dev-time Node shims for Vite, Vitest, and CLI operations; they are not production runtimes.
