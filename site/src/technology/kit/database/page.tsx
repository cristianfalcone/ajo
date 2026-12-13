import { Cards, Code, H2, H3, Note, Source, Steps, Table } from '../../../docs/ui'

export default () => (
  <>
    <p>
      Kit uses <strong>SQLite</strong> with <a href="https://kysely.dev">Kysely</a>, giving you full TypeScript
      autocompletion over every table and column without an ORM or a separate database server. Your app talks to one
      clean <code>ajo-kit/database</code> API in both places: <code>better-sqlite3</code> during local development and
      Ajo Engine’s built-in SQLite module in production.
    </p>

    <H2 id="connect">Define your schema once</H2>
    <p>
      Describe your tables in <code>src/database.ts</code> and export a typed <code>db()</code> helper. On the first
      query, Kit opens the shared SQLite connection automatically (at <code>DATABASE_PATH</code> or{' '}
      <code>./database.sqlite</code>):
    </p>
    <Code lang="ts" title="src/database.ts" code={`import { db as database, type Generated, type Selectable } from 'ajo-kit/database'

interface Notes {
  id: Generated<number>
  title: string
  body: string
  pinned: Generated<number>
  created: Generated<string>
}

export interface Database {
  notes: Notes
}

export type Note = Pick<Selectable<Notes>, 'id' | 'title' | 'created'>

export const db = () => database<Database>()`} />
    <p>
      <code>Generated</code> marks columns SQLite fills in automatically so inserts can omit them. Guard{' '}
      <code>src/database.ts</code> in <code>vite.config.ts</code> so browser code can never import it by accident:
    </p>
    <Code lang="ts" code={`plugins: [...kit({ guard: [/\\/src\\/database/] })]`} />
    <Table
      head={['Export', 'What it does']}
      rows={[
        [<code>db&lt;T&gt;()</code>, <>Returns the shared <code>Kysely&lt;T&gt;</code> connection, opening the default database on first use.</>],
        [<code>connect(path?)</code>, <>Opens the shared connection at a custom file path (no-op if already on that path; throws if switching paths).</>],
        [<code>close()</code>, 'Destroys Kysely and closes the SQLite handle.'],
        [<code>sql</code>, <>Kysely’s tagged template for raw SQL fragments like <code>{'sql`CURRENT_TIMESTAMP`'}</code>.</>],
        ['Types', <><code>Kysely</code>, <code>Generated</code>, <code>Selectable</code>, and <code>Insertable</code>.</>],
      ]}
    />

    <H2 id="queries">Query safely in loaders and actions</H2>
    <p>
      Always name columns explicitly with <code>select([...])</code> instead of <code>selectAll()</code> (so private
      columns never leak into browser route payloads), and cap lists with <code>limit()</code>:
    </p>
    <Code lang="ts" title="src/notes/handler.ts" code={`import type { Request } from 'ajo-kit'
import { db } from '../database'

export async function page(req: Request) {
  req.track?.('notes')
  const notes = await db()
    .selectFrom('notes')
    .select(['id', 'title', 'created'])
    .orderBy('id', 'desc')
    .limit(50)
    .execute()

  return { notes }
}`} />
    <p>
      When a write touches multiple statements, wrap them in a transaction and call <code>action.emit()</code>{' '}
      <em>after</em> the transaction commits so live tabs never read half-written data:
    </p>
    <Code lang="ts" title="src/notes/handler.ts" code={`import type { ActionContext, Request, Response } from 'ajo-kit'
import { number, object, parse } from 'ajo-kit/validate'
import { db } from '../database'

const Pin = object({ id: number() })

export const actions = {
  async pin(req: Request, _res: Response, action: ActionContext) {
    const { id } = parse(Pin, req.body)

    await db().transaction().execute(async trx => {
      await trx.updateTable('notes').set({ pinned: 0 }).where('pinned', '=', 1).execute()
      await trx.updateTable('notes').set({ pinned: 1 }).where('id', '=', id).execute()
    })

    action.emit('notes')
    return { ok: true }
  },
}`} />

    <H2 id="migrations">Schema migrations</H2>
    <p>
      Every schema change lives in a numbered file under <code>db/migrations/</code> exporting <code>up()</code> and{' '}
      <code>down()</code>:
    </p>
    <Steps>
      <li>
        <p>Generate the next numbered file:</p>
        <Code lang="sh" code={`pnpm kit migrate create notes`} />
      </li>
      <li>
        <p>Fill in <code>up()</code> and <code>down()</code>:</p>
        <Code lang="ts" title="db/migrations/0001_notes.ts" code={`import { sql, type Kysely } from 'ajo-kit/database'

export async function up(db: Kysely<any>): Promise<void> {
  await db.schema
    .createTable('notes')
    .addColumn('id', 'integer', column => column.primaryKey())
    .addColumn('title', 'text', column => column.notNull())
    .addColumn('body', 'text', column => column.notNull().defaultTo(''))
    .addColumn('pinned', 'integer', column => column.notNull().defaultTo(0))
    .addColumn('created', 'text', column => column.notNull().defaultTo(sql\`CURRENT_TIMESTAMP\`))
    .execute()
}

export async function down(db: Kysely<any>): Promise<void> {
  await db.schema.dropTable('notes').execute()
}`} />
      </li>
      <li>
        <p>Run pending migrations and inspect their status:</p>
        <Code lang="sh" code={`pnpm kit migrate up
pnpm kit migrate status`} />
      </li>
    </Steps>
    <Table
      head={['Command', 'What it does']}
      rows={[
        [<code>kit migrate create &lt;name&gt;</code>, <>Creates <code>db/migrations/NNNN_name.ts</code> with empty <code>up()</code> and <code>down()</code>.</>],
        [<code>kit migrate up</code>, 'Applies all pending migrations in order.'],
        [<code>kit migrate down</code>, 'Rolls back the single most recently executed migration.'],
        [<code>kit migrate status</code>, <>Lists every migration as applied (<code>✓</code>) or pending (<code>○</code>).</>],
      ]}
    />
    <p>
      Migration commands default to <code>./database.sqlite</code> (they do not read <code>DATABASE_PATH</code>); pass{' '}
      <code>-d ./notes.sqlite</code> if your database lives elsewhere. Keep three rules in mind:
    </p>
    <ul>
      <li><strong>Strict naming:</strong> four digits, underscore, lowercase words separated by underscores (<code>.ts</code>, <code>.js</code>, <code>.mts</code>, <code>.mjs</code>, <code>.cts</code>, or <code>.cjs</code>). Gaps, duplicates, or missing exports stop before anything runs.</li>
      <li><strong>Erasable TypeScript:</strong> Node type-strips migrations directly, so avoid <code>enum</code>, <code>namespace</code>, and parameter properties.</li>
      <li><strong>Never edit shipped migrations:</strong> once a migration has run on real data, leave it alone and add a new one.</li>
    </ul>
    <Note kind="caution" title="One migration per step">
      <p>
        Kysely’s SQLite adapter runs migrations sequentially without one giant outer transaction. If migration 3 fails,
        migrations 1 and 2 stay applied, so keep each migration small and focused.
      </p>
    </Note>

    <H3 id="sources">How plugin migrations fit in</H3>
    <p>
      Kit automatically discovers migrations from installed <code>ajo-*</code> plugins (such as{' '}
      <code>ajo-kit-auth</code>; see <a href="/technology/kit/build#plugins">plugins</a>) and tracks everything in one shared
      history using qualified names:
    </p>
    <Table
      head={['Source', 'History name']}
      rows={[
        ['Your project', <code>project/0001_notes</code>],
        [<><code>ajo-kit-auth</code> plugin</>, <code>plugin/ajo-kit-auth/0001_initial</code>],
      ]}
    />
    <p>
      Because <code>plugin/…</code> sorts before <code>project/…</code> on a fresh database, plugin tables exist before
      yours run so your foreign keys can reference them cleanly:
    </p>
    <Code lang="text" code={`✓ plugin/ajo-kit-auth/0001_initial
✓ plugin/ajo-kit-auth/0002_passkeys
○ project/0001_notes`} />

    <H2 id="seeds">Sample data with seeds</H2>
    <p>
      Put local fixture scripts in <code>db/seeds/*.ts</code> exporting <code>seed(db)</code> and run{' '}
      <code>pnpm kit seed</code> (supports <code>-d</code>). Seeds run in Node only and are never bundled into
      production:
    </p>
    <Code lang="ts" title="db/seeds/0001_notes.ts" code={`import type { Kysely } from 'ajo-kit/database'
import type { Database } from '../../src/database'

export async function seed(db: Kysely<Database>) {
  await db.deleteFrom('notes').execute()
  await db.insertInto('notes').values([
    { title: 'Groceries', body: 'Garlic, bread, olive oil.' },
    { title: 'Ideas', body: 'A journal that updates across tabs.' },
  ]).execute()
}`} />

    <H2 id="settings">SQLite defaults under the hood</H2>
    <p>Kit tunes every SQLite connection automatically (Ajo Engine uses stricter durability and keeps temp storage in RAM):</p>
    <Table
      head={['Setting', 'Node (dev / tests / CLI)', 'Ajo Engine (production)']}
      rows={[
        ['Journal mode', 'WAL', 'WAL for writable files'],
        ['Foreign keys', 'On', 'On'],
        ['Busy timeout', '5000 ms', '5000 ms'],
        [<code>synchronous</code>, <code>NORMAL</code>, <><code>FULL</code> (survives power loss)</>],
        ['Temp store', 'SQLite default', 'Memory (never writes outside declared roots)'],
      ]}
    />

    <H2 id="data-on-disk">Running SQLite on Ajo Engine</H2>
    <p>
      Production runs one engine process against one local SQLite file. Declare its allowed data directory in{' '}
      <code>package.json</code>:
    </p>
    <Code lang="json" title="package.json" code={`{
  "kit": {
    "engine": {
      "fs": { "roots": ["/ajo/data"] }
    }
  }
}`} />
    <p>
      Then point <code>AJO_DATA</code> at that existing writable directory and pass a relative{' '}
      <code>DATABASE_PATH</code> (for example, <code>notes.sqlite</code> resolves to <code>/ajo/data/notes.sqlite</code>):
    </p>
    <Code lang="sh" code={`NODE_ENV=production APP_URL=http://localhost:8080 \\
AJO_DATA=/ajo/data DATABASE_PATH=notes.sqlite \\
  pnpm exec ajo-engine dist/ajo`} />
    <ul>
      <li><strong>Confined to declared roots:</strong> setting <code>AJO_DATA</code> alone grants nothing; paths outside declared roots or containing <code>..</code> are rejected (<code>:memory:</code> is allowed).</li>
      <li><strong>Automatic startup migrations:</strong> on startup, the engine connects to <code>DATABASE_PATH</code> (default <code>./database.sqlite</code>), runs compiled migrations, runs your <a href="/technology/kit/api#bootstrap">bootstrap hook</a>, and only then opens HTTP traffic.</li>
      <li><strong>More details:</strong> see <a href="/technology/kit/build#engine-config">Build and configuration</a> and <a href="/technology/engine/run">Seal and run</a>.</li>
    </ul>

    <H2 id="backups">Backups</H2>
    <Note kind="caution" title="Do not copy a live WAL database file by hand">
      <p>
        Kit does not back up your database on its own, and in WAL mode recent writes sit in a sibling <code>-wal</code>{' '}
        file. On Ajo Server, the host owns safe online backups (<a href="/technology/server/host">The host</a>). Wherever you
        host your app, pick a backup destination and rehearse a restore before relying on live data.
      </p>
    </Note>

    <Cards items={[
      ['/technology/kit/live', 'Live updates', 'Emit topics after commits so open browser tabs refresh.'],
      ['/technology/kit/build', 'Build and configuration', 'Declare engine roots, env vars, and plugins.'],
      ['/technology/engine/run', 'Seal and run', 'Run your sealed app with a persistent data directory.'],
    ]} />
    <Source href="https://github.com/cristianfalcone/ajo/blob/main/packages/ajo-kit/README.md" />
  </>
)
