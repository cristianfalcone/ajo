// The invitation lifecycle against a real database, and the pairing contract
// with the bootstrap: src/invite.ts mints and redeems inside the bundle,
// runtime/server.mjs mints the owner's first invitation outside it, and the
// two files cannot import each other — so the token recipe is asserted
// textually on both, and behaviorally by redeeming a token minted the
// bootstrap's way.

import { createHash, randomBytes } from 'node:crypto'
import { readFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'
import { beforeAll, expect, test } from 'vitest'
import { migrate } from './database'

const app = fileURLToPath(new URL('../', import.meta.url))

process.env.AJO_DB = ':memory:'

const { db } = await import('../src/data')
const invite = await import('../src/invite')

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
	// The exact recipe runtime/server.mjs uses, reproduced: if either side
	// drifts, this stops resolving.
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

test('both sides of the pairing spell the same token primitive', () => {
	const module = readFileSync(`${app}src/invite.ts`, 'utf8')
	const bootstrap = readFileSync(`${app}runtime/server.mjs`, 'utf8')

	for (const [name, recipe] of [
		['prefix', "'ajoinv_' + randomBytes(32).toString('base64url')"],
		['digest', "createHash('sha256').update("],
		['encoding', ".digest('hex')"],
	] as const) {
		expect(module, `src/invite.ts lost the ${name} recipe`).toContain(recipe)
		expect(bootstrap, `runtime/server.mjs lost the ${name} recipe`).toContain(recipe)
	}
})
