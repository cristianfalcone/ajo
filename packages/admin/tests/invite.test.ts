// The admin's consumption of the auth package's invitations: the bootstrap
// mints through it, the project migration moves pending rows into it without
// breaking outstanding claim links, and a team invitation attaches through
// the team. The invitation mechanics themselves are the package's own suite.

import { createHash, randomBytes } from 'node:crypto'
import { beforeAll, expect, test, vi } from 'vitest'
import { migrate } from './database'

process.env.DATABASE_PATH = ':memory:'

const database = await import('ajo-kit/database')
database.connect(':memory:')
const { db } = await import('../src/data')
const { invite, team } = await import('ajo-kit-auth')
const wares = await import('../src/wares')

beforeAll(async () => {
	await migrate(db())
})

test('bootstrap mints one live Owner invitation and is idempotent', async () => {
	const output = vi.spyOn(console, 'log').mockImplementation(() => undefined)
	const config = { database: ':memory:', host: '127.0.0.1', port: 8080 }

	await wares.bootstrap({ db: db(), config })
	await wares.bootstrap({ db: db(), config })

	const pending = await db()
		.selectFrom('invites')
		.select(['role', 'accepted', 'revoked'])
		.where('role', '=', 'owner')
		.execute()

	expect(pending).toEqual([{ role: 'owner', accepted: null, revoked: null }])
	expect(output).toHaveBeenCalledTimes(1)
	expect(output.mock.calls[0]?.[0]).toMatch(/^ajo_admin_bootstrap_invite\t\/claim\/ajoinv_/)
	output.mockRestore()
})

// The move must not break an outstanding claim link: the token protocol and
// stored hashes are identical on both sides, so a row copied by 0003_invites
// keeps redeeming through the package.
test('the migration carries a pending legacy invitation across, link intact', async () => {
	const { Kysely, SqliteDialect } = await import('kysely')
	const { default: Database } = await import('better-sqlite3')
	const fresh = new Kysely<any>({ dialect: new SqliteDialect({ database: new Database(':memory:') }) })

	// The exact boot replay of a pre-move database: plugin migrations first
	// (name order), then the project's, stopping short of the move itself.
	await migrate(fresh, { until: '0002_teams' })

	const plain = 'ajoinv_' + randomBytes(32).toString('base64url')
	await fresh
		.insertInto('invitations')
		.values({
			id: createHash('sha256').update(plain).digest('hex'),
			role: 'owner',
			name: 'Carried Over',
			team: null,
			expiry: new Date(Date.now() + 60_000).toISOString(),
			accepted: null,
			acceptor: null,
			revoked: null,
		})
		.execute()

	const { up: moved } = await import('../db/migrations/0003_invites')
	await moved(fresh)

	const carried = await fresh
		.selectFrom('invites')
		.select(['id', 'role', 'name', 'email', 'inviter', 'accepted', 'revoked'])
		.executeTakeFirstOrThrow()
	expect(carried).toEqual({
		id: createHash('sha256').update(plain).digest('hex'),
		role: 'owner',
		name: 'Carried Over',
		email: null,
		inviter: null,
		accepted: null,
		revoked: null,
	})

	// The legacy table is gone — the copy is a move, not a fork.
	const tables = await fresh
		.selectFrom('sqlite_master')
		.select('name')
		.where('type', '=', 'table')
		.where('name', '=', 'invitations')
		.execute()
	expect(tables).toEqual([])

	await fresh.destroy()
})

// The attachment point is the scope: a team invitation joins the acceptor to
// the team with the invited role and grants nothing globally; a global one
// keeps landing in members. The auth guards read authority from where the
// row lives, so a swapped attachment would silently widen or void a grant.
test('accepting a team invitation attaches through the team, never globally', async () => {
	const crew = await team.create('invited-crew')
	const token = await invite.create({ role: 'developer', team: crew })

	const user = await invite.accept(token, { name: 'Scoped Dev', email: 'scoped@invite.dev' })
	expect(user).not.toBeNull()

	const membership = await db()
		.selectFrom('members')
		.select(['role'])
		.where('user', '=', user!)
		.execute()
	expect(membership).toEqual([])

	const teammates = await team.members(crew)
	expect(teammates).toHaveLength(1)
	expect(teammates[0]).toMatchObject({ user: user!, email: 'scoped@invite.dev', role: 'developer' })
})
