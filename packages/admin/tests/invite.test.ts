// The invitation lifecycle against a real database, including the root
// bootstrap that now uses the same bundled invitation primitive.

import { createHash, randomBytes } from 'node:crypto'
import { readFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'
import { beforeAll, expect, test, vi } from 'vitest'
import { migrate } from './database'

const app = fileURLToPath(new URL('../', import.meta.url))

process.env.DATABASE_PATH = ':memory:'

const database = await import('ajo-kit/database')
database.connect(':memory:')
const { db } = await import('../src/data')
const invite = await import('../src/invite')
const wares = await import('../src/wares')

beforeAll(async () => {
	await migrate(db())
})

// A registered credential is what closes the re-entry window; this is the
// minimal legal row.
const credential = (user: number) => db()
	.insertInto('credentials')
	.values({
		id: `credential-${user}`,
		user,
		handle: 'handle',
		key: 'key',
		alg: -7,
		counter: 0,
		transports: null,
		verified: null,
		eligible: 0,
		backed: 0,
		last: null,
	})
	.execute()

test('bootstrap mints one live Owner invitation and is idempotent', async () => {
	const output = vi.spyOn(console, 'log').mockImplementation(() => undefined)
	const config = { database: ':memory:', host: '127.0.0.1', port: 8080 }

	await wares.bootstrap({ db: db(), config })
	await wares.bootstrap({ db: db(), config })

	const pending = await db()
		.selectFrom('invitations')
		.select(['role', 'accepted', 'revoked'])
		.where('role', '=', 'owner')
		.execute()

	expect(pending).toEqual([{ role: 'owner', accepted: null, revoked: null }])
	expect(output).toHaveBeenCalledTimes(1)
	expect(output.mock.calls[0]?.[0]).toMatch(/^ajo_admin_bootstrap_invite\t\/claim\/ajoinv_/)
	output.mockRestore()
})

test('a minted invitation resolves and a foreign token does not', async () => {
	const plain = await invite.create({ role: 'owner', name: 'The Owner' })

	expect(plain).toMatch(/^ajoinv_[A-Za-z0-9_-]{43}$/)
	expect(await invite.get(plain)).toEqual({ role: 'owner', name: 'The Owner', user: null })
	expect(await invite.get('not-a-token')).toBeNull()
})

test('accepting creates the account with its role and normalized email', async () => {
	const plain = await invite.create({ role: 'owner' })
	const user = await invite.accept(plain, { name: ' Cris ', email: ' Owner@Example.DEV ' })

	expect(user).toBeTypeOf('number')

	const account = await db()
		.selectFrom('users')
		.select(['name', 'email', 'password'])
		.where('id', '=', user!)
		.executeTakeFirstOrThrow()

	expect(account).toEqual({ name: 'Cris', email: 'owner@example.dev', password: null })

	const role = await db()
		.selectFrom('members')
		.innerJoin('roles', 'roles.id', 'members.role')
		.select('roles.name')
		.where('members.user', '=', user!)
		.executeTakeFirstOrThrow()

	expect(role.name).toBe('owner')
})

test('the re-entry window: accepted stays presentable until a credential lands', async () => {
	const plain = await invite.create({ role: 'owner' })
	const user = await invite.accept(plain, { name: 'A', email: 'reentry@example.dev' })

	// The ceremony died; the same token names the same account again, and the
	// second submission's fields do not overwrite the first's.
	expect(await invite.get(plain)).toEqual({ role: 'owner', name: '', user })
	expect(await invite.accept(plain, { name: 'B', email: 'other@example.dev' })).toBe(user)

	const account = await db()
		.selectFrom('users')
		.select('email')
		.where('id', '=', user!)
		.executeTakeFirstOrThrow()
	expect(account.email).toBe('reentry@example.dev')

	// The first credential closes the window for good.
	await credential(user!)
	expect(await invite.get(plain)).toBeNull()
	expect(await invite.accept(plain, { name: 'C', email: 'third@example.dev' })).toBeNull()
})

test('expiry and revocation both kill a token', async () => {
	const expired = await invite.create({ role: 'owner', ttl: -1000 })
	expect(await invite.get(expired)).toBeNull()
	expect(await invite.accept(expired, { name: '', email: 'late@example.dev' })).toBeNull()

	const revoked = await invite.create({ role: 'owner' })
	await invite.revoke(invite.identity(revoked))
	expect(await invite.get(revoked)).toBeNull()
})

test('a token minted the bootstrap way redeems through this module', async () => {
	// A wire-compatible token created outside the module still redeems.
	const plain = 'ajoinv_' + randomBytes(32).toString('base64url')

	await db()
		.insertInto('invitations')
		.values({
			id: createHash('sha256').update(plain).digest('hex'),
			role: 'owner',
			name: '',
			expiry: new Date(Date.now() + 60_000).toISOString(),
			accepted: null,
			acceptor: null,
			revoked: null,
		})
		.execute()

	expect(await invite.get(plain)).toEqual({ role: 'owner', name: '', user: null })
})

test('bootstrap delegates to the one token primitive in the engine bundle', () => {
	const module = readFileSync(`${app}src/invite.ts`, 'utf8')
	const bootstrap = readFileSync(`${app}src/wares.ts`, 'utf8')

	expect(module).toContain("'ajoinv_' + randomBase64Url(32)")
	expect(module).toContain('sha256Hex(token)')
	expect(bootstrap).toContain("invite.create({ role: 'owner' })")
})

// The attachment point is the scope: a team invitation joins the acceptor to
// the team with the invited role and grants nothing globally; a global one
// keeps landing in members. The auth guards read authority from where the
// row lives, so a swapped attachment would silently widen or void a grant.
test('accepting a team invitation attaches through the team, never globally', async () => {
	const { team } = await import('ajo-kit-auth')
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
