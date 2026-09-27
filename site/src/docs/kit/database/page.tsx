import { Cards, Code, H2, H3, Note, Source, Steps, Table } from '../../ui'

export default () => (
  <>
    <p>
      Kit stores data in SQLite and queries it through <a href="https://kysely.dev">Kysely</a>, a typed SQL query
      builder. One shared connection serves the whole process. During development, tests and CLI commands the connection
      comes from <code>better-sqlite3</code> on Node; in production it comes from the engine’s own SQLite module. Your
      code uses the same <code>ajo-kit/database</code> API in both places.
    </p>

    <H2 id="connect">Connect</H2>
    <p>
      Describe your tables once and export a typed accessor. This mirrors the official starter’s{' '}
      <code>src/database.ts</code>.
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
      <code>Generated</code> marks columns the database fills in, so inserts may omit them. The first query opens the
      shared connection at <code>DATABASE_PATH</code>, or <code>./database.sqlite</code> when it is unset. This module
      must never reach the browser, so add it to the client guard in{' '}
      <code>vite.config.ts</code>:
    </p>
    <Code lang="ts" code={`plugins: [...kit({ guard: [/\\/src\\/database/] })]`} />
    <Table
      head={['Export', 'Purpose']}
      rows={[
        [<code>connect(path?)</code>, <>Opens the shared connection at <code>path</code>, by default <code>DATABASE_PATH</code> or <code>./database.sqlite</code>. Call it only to choose another file. Connecting again to the same path does nothing; a different path throws.</>],
        [<code>db&lt;T&gt;()</code>, <>Returns the shared <code>Kysely&lt;T&gt;</code> instance, opening the default path on first use if nothing is connected.</>],
        [<code>close()</code>, 'Destroys the Kysely instance and closes SQLite.'],
        [<code>sql</code>, <>Kysely’s tag for raw SQL fragments, such as <code>{'sql`CURRENT_TIMESTAMP`'}</code>.</>],
        ['Types', <><code>Kysely</code>, <code>Generated</code>, <code>Selectable</code> and <code>Insertable</code>.</>],
      ]}
    />

    <H2 id="queries">Query</H2>
    <p>
      Loaders read, actions write. Name the columns you need with <code>select([...])</code> rather than{' '}
      <code>selectAll()</code>: the route payload is sent to the browser, and an explicit list keeps new or private
      columns from leaking into it. Bound lists with <code>limit()</code>.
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
      When one logical change takes several statements, run them in a transaction so they land together or not at
      all. Emit topics only after it commits, so live pages never reload data that might still roll back.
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

    <H2 id="settings">Connection settings</H2>
    <p>Kit configures every connection when it opens. The two hosts differ in one durability setting.</p>
    <Table
      head={['Setting', 'Node (development, tests, CLI)', 'Ajo Engine']}
      rows={[
        ['Journal', 'WAL', 'WAL for writable file databases'],
        ['Foreign keys', 'On', 'On'],
        ['Busy timeout', '5000 ms', '5000 ms'],
        [<code>synchronous</code>, <code>NORMAL</code>, <><code>FULL</code>, so a committed transaction survives power loss</>],
        ['Temporary storage', 'SQLite default', 'In memory, so nothing spills outside the declared roots'],
      ]}
    />

    <H2 id="migrations">Migrations</H2>
    <p>
      Schema changes live in numbered files under <code>db/migrations</code>. Each one exports <code>up()</code> and{' '}
      <code>down()</code>.
    </p>
    <Steps>
      <li>
        <p>Create the next file. Kit picks the number and turns the name into lowercase words joined by underscores.</p>
        <Code lang="sh" code={`pnpm exec kit migrate create notes`} />
      </li>
      <li>
        <p>Write both directions.</p>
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
        <p>Apply it, and check what has run.</p>
        <Code lang="sh" code={`pnpm exec kit migrate up
pnpm exec kit migrate status`} />
      </li>
    </Steps>
    <Table
      head={['Command', 'Effect']}
      rows={[
        [<code>kit migrate create &lt;name&gt;</code>, <>Writes <code>db/migrations/NNNN_name.ts</code> with empty <code>up()</code> and <code>down()</code>.</>],
        [<code>kit migrate up</code>, 'Runs every pending migration.'],
        [<code>kit migrate down</code>, 'Rolls back the single most recently executed migration, whichever source it came from.'],
        [<code>kit migrate status</code>, <>Lists each migration as executed (<code>✓</code>) or pending (<code>○</code>).</>],
      ]}
    />
    <p>
      <code>up</code>, <code>down</code> and <code>status</code> use <code>./database.sqlite</code> unless you pass{' '}
      <code>-d</code> or <code>--database</code>. They do not read <code>DATABASE_PATH</code>, so if your application
      uses another file, pass the same path: <code>pnpm exec kit migrate up -d ./notes.sqlite</code>.
    </p>
    <ul>
      <li>
        File names are a four-digit number and an underscore, then lowercase letters or digits in words joined by
        underscores, with a{' '}
        <code>.ts</code>, <code>.js</code>, <code>.mts</code>, <code>.mjs</code>, <code>.cts</code> or <code>.cjs</code> extension.
      </li>
      <li>
        The CLI runs TypeScript migrations with Node’s built-in type stripping, so they must use erasable syntax only:
        no <code>enum</code>, <code>namespace</code> or parameter properties.
      </li>
      <li>
        A gap in the numbering, a duplicate name, an invalid file name or a missing <code>up()</code> or{' '}
        <code>down()</code> stops the command before any migration runs.
      </li>
      <li>
        Treat a migration as immutable once it has run anywhere that matters. Change the schema by adding the next one.
      </li>
    </ul>
    <Note kind="caution" title="No wrapping transaction">
      <p>
        Pending migrations run one after another, and each is recorded as it succeeds. Kysely’s SQLite adapter does not
        wrap the run in a single transaction, so when one fails the run stops and the migrations before it stay applied.
        Keep each migration small enough to reason about on its own.
      </p>
    </Note>

    <H3 id="sources">Sources and identities</H3>
    <p>
      Kit combines your migrations with those of installed plugins. A plugin is an <code>ajo-*</code> package whose{' '}
      <code>package.json</code> has a <code>kit.migrations</code> folder; <a href="/docs/kit/build#plugins">plugin
      discovery</a> covers the rules. Each folder numbers its own files from <code>0001</code> without gaps, so a plugin
      and your application may both have a <code>0001_initial</code>. The history stores qualified names:
    </p>
    <Table
      head={['Source', 'Stored as']}
      rows={[
        ['Your application', <code>project/0001_notes</code>],
        [<>The <code>ajo-kit-auth</code> plugin</>, <code>plugin/ajo-kit-auth/0001_initial</code>],
      ]}
    />
    <p>
      All sources share one Kysely migrator and one history table. Pending migrations run in order of their qualified
      names, so on a fresh database plugin migrations run before yours, and your tables can reference theirs. A plugin
      may later add its next migration after one of yours has run. <code>status</code> fails when the history
      names a migration no source provides any longer, rather than guessing.
    </p>
    <Code lang="text" code={`✓ plugin/ajo-kit-auth/0001_initial
✓ plugin/ajo-kit-auth/0002_passkeys
○ project/0001_notes`} />

    <H2 id="seeds">Seeds</H2>
    <p>
      <code>kit seed</code> fills a development database with sample data. It imports every <code>.ts</code> file in{' '}
      <code>db/seeds</code> in file-name order and calls its exported <code>seed(db)</code> with the Kysely instance.
      Like the migration commands, it takes <code>-d</code> and defaults to <code>./database.sqlite</code>.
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
    <p>
      Seeds run on Node only and are not part of the production build. Import application types with{' '}
      <code>import type</code>, as above, and query through the <code>db</code> argument, which is connected to the
      file that <code>-d</code> names.
    </p>

    <H2 id="data-on-disk">Data on disk in production</H2>
    <p>
      The supported production topology is one engine process with one SQLite file on persistent local disk. The
      engine confines filesystem and SQLite access to the roots the application declares, so declare the data
      directory in <code>package.json</code>:
    </p>
    <Code lang="json" title="package.json" code={`{
  "kit": {
    "engine": {
      "fs": { "roots": ["/ajo/data"] }
    }
  }
}`} />
    <p>
      Create that writable directory in the runtime, then start the engine with <code>AJO_DATA=/ajo/data</code> and a
      relative <code>DATABASE_PATH</code> such as <code>notes.sqlite</code>. The file then lives at{' '}
      <code>/ajo/data/notes.sqlite</code>.
    </p>
    <Code lang="sh" code={`NODE_ENV=production APP_URL=http://localhost:8080 \\
AJO_DATA=/ajo/data DATABASE_PATH=notes.sqlite \\
  /path/to/ajo-toolchain/node_modules/.bin/ajo-engine dist/ajo`} />
    <ul>
      <li>
        The data path must sit inside a declared root. Setting <code>AJO_DATA</code> alone grants nothing.
      </li>
      <li>
        On the engine, <code>DATABASE_PATH</code> resolves beneath <code>AJO_DATA</code>: empty and <code>.</code>{' '}
        segments are dropped, <code>..</code> segments and paths outside the declared roots are refused, and a file
        database without a data root fails. <code>:memory:</code> is accepted as is.
      </li>
      <li>
        When the build uses the database, the artifact requires a data root, and the engine refuses to start without
        an available <code>AJO_DATA</code>. Every declared root must be valid and available at startup.
      </li>
      <li>
        Roots are absolute paths. Create them inside a disposable container or virtual machine rather than on a shared
        workstation.
      </li>
      <li>
        When the application uses the database, the engine connects to <code>DATABASE_PATH</code> (default{' '}
        <code>./database.sqlite</code>) at startup and runs the compiled migrations before it runs the <a href="/docs/kit/api#bootstrap">bootstrap hook</a> or accepts a
        request. Application queries through <code>db()</code> share that connection.
      </li>
    </ul>
    <p>
      <a href="/docs/kit/build#engine-config">Build and configuration</a> lists every <code>kit.engine</code> field, and{' '}
      <a href="/docs/engine/run">Seal and run</a> covers sealing and running the App.
    </p>

    <H2 id="backups">Backups</H2>
    <Note kind="caution" title="Your data, your backups">
      <p>
        Ajo Kit does not back up your database. In WAL mode recent commits live in a <code>-wal</code> file beside the
        database, so copying only the main file of a running database is not a reliable backup.
      </p>
      <p>
        On Ajo Server, backups are a host concern; see <a href="/docs/server/host">The host</a>. Wherever the application
        runs, choose a backup destination and rehearse a restore before relying on its data.
      </p>
    </Note>

    <Cards items={[
      ['/docs/kit/live', 'Live updates', 'Emit topics after commits so pages refresh.'],
      ['/docs/kit/build', 'Build and configuration', 'Declare engine authority and plugins.'],
      ['/docs/engine/run', 'Seal and run', 'Run the sealed application with its data root.'],
    ]} />
    <Source href="https://github.com/cristianfalcone/ajo-kit/blob/main/packages/ajo-kit/README.md" />
  </>
)
