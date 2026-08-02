// The production entry, deliberately not ajo-kit/node's start(): that module
// imports vite at module scope and would drag the whole build toolchain into
// the container. Since auth landed, two things happen before the server
// exists — the schema migrates to latest, and a host with no accounts mints
// the owner's one-time invitation. Both only where a database is configured:
// dev migrates through the kit CLI against the workspace instead.

import { createHash, randomBytes } from 'node:crypto'
import { readFile, readdir } from 'node:fs/promises'
import { createServer } from 'node:http'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'
import polka from 'polka'
import sirv from 'sirv'

const root = process.cwd()
const database = process.env.AJO_DB

if (database) {
	const { default: Database } = await import('better-sqlite3')
	const { Kysely, SqliteDialect } = await import('kysely')
	const { Migrator } = await import('kysely/migration')

	// The same pragmas the kit's connect() applies: this handle and the
	// bundle's lazy one are two connections to one WAL database, and they
	// must agree on how it behaves.
	const sqlite = new Database(database)
	sqlite.pragma('journal_mode = WAL')
	sqlite.pragma('foreign_keys = ON')
	sqlite.pragma('busy_timeout = 5000')
	sqlite.pragma('synchronous = NORMAL')

	const db = new Kysely({ dialect: new SqliteDialect({ database: sqlite }) })

	// The pruned container has no node_modules to discover plugins in, so
	// discovery happened at image build time: the Containerfile copied each
	// source's migration folder under ./migrations/<qualified prefix>. This
	// provider replays exactly the identities `kit migrate` writes, so a
	// database that ever meets both tools tells one history.
	const provider = {
		async getMigrations() {
			const migrations = {}
			for (const source of [
				{ folder: join(root, 'migrations/plugin/ajo-kit-auth'), id: 'plugin/ajo-kit-auth' },
				{ folder: join(root, 'migrations/project'), id: 'project' },
			]) {
				const files = await readdir(source.folder).catch(() => [])
				for (const file of files.filter(name => /\.(js|ts)$/.test(name) && !name.endsWith('.d.ts')).sort()) {
					migrations[`${source.id}/${file.replace(/\.(js|ts)$/, '')}`] =
						await import(pathToFileURL(join(source.folder, file)).href)
				}
			}
			return migrations
		},
	}

	const { error, results } = await new Migrator({ db, provider, allowUnorderedMigrations: true }).migrateToLatest()

	for (const result of results ?? []) {
		process.stdout.write(`ajo_admin_migration\t${result.migrationName}\t${result.status.toLowerCase()}\n`)
	}

	// Fail closed: a server on a half-migrated schema would answer wrongly,
	// with authority. The container exiting is the honest signal.
	if (error) {
		console.error(error)
		process.exit(1)
	}

	// The owner's way in. No accounts and no live invitation: mint one and
	// print it once. The token protocol pairs with src/invite.ts — 32 random
	// bytes, base64url on the wire, sha256 hex in the row — and
	// tests/invite.test.ts pins both files to the same recipe. Printing to
	// stdout is deliberate: the container log is a console only the host
	// operator reads, and the invitation dies in 24 hours or on first use.
	// Expired unused: the next boot mints a fresh one.
	const now = new Date().toISOString()
	const accounts = await db
		.selectFrom('users')
		.select(({ fn }) => fn.countAll().as('total'))
		.executeTakeFirst()

	if (Number(accounts?.total ?? 0) === 0) {
		const pending = await db
			.selectFrom('invitations')
			.select('id')
			.where('accepted', 'is', null)
			.where('revoked', 'is', null)
			.where('expiry', '>=', now)
			.executeTakeFirst()

		if (!pending) {
			const plain = 'ajoinv_' + randomBytes(32).toString('base64url')

			await db
				.insertInto('invitations')
				.values({
					id: createHash('sha256').update(plain).digest('hex'),
					role: 'owner',
					name: '',
					expiry: new Date(Date.now() + 24 * 60 * 60 * 1000).toISOString(),
					accepted: null,
					acceptor: null,
					revoked: null,
				})
				.execute()

			process.stdout.write(`ajo_admin_bootstrap_invite\t/claim/${plain}\n`)
		}
	}

	// The bundle opens its own lazy connection when auth first queries; this
	// one has done its two jobs.
	await db.destroy()
}

const markers = /<!--\s*ssr:([A-Za-z0-9_]+)\s*-->/g
const compile = (html) => {
	const parts = html.split(markers)
	return (slots) => parts.map((part, i) => i % 2 ? slots[part] ?? '' : part).join('')
}

const { create } = await import(pathToFileURL(join(root, 'dist/server/server.js')).href)
const inner = await create(compile(await readFile(join(root, 'dist/client/index.html'), 'utf-8')))

const app = polka()
app.use(sirv(join(root, 'dist/client'), { extensions: [] }))
app.use((req, res) => inner.handler(req, res))

const port = Number(process.env.PORT ?? 8080)
createServer(app.handler).listen(port, '0.0.0.0', () => {
	process.stdout.write(`ajo_admin_listen\t${port}\n`)
	process.stdout.write(`ajo_admin_boot_rss_kib\t${Math.round(process.memoryUsage.rss() / 1024)}\n`)
})
