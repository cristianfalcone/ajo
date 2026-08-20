// The ceremony actions at the handler level: what the admin adds on top of
// the auth package. The cryptographic ceremonies themselves are the package's
// tested ground — what belongs to this App is the invitation dance around
// registration, the uniformity of its failures (a refusal reason names server
// internals, so none may leave), and the relying-party configuration.

import { fileURLToPath } from 'node:url'
import { beforeAll, expect, test } from 'vitest'
import { migrate } from './database'

fileURLToPath(new URL('../', import.meta.url))

process.env.DATABASE_PATH = ':memory:'

const database = await import('ajo-kit/database')
database.connect(':memory:')
const { db } = await import('../src/data')
// Configures the auth store and the relying party — the same module the
// server composes in front of every route.
await import('../src/wares')
const { invite } = await import('ajo-kit-auth')
const claim = await import('../src/(public)/claim/[token]/handler')
const login = await import('../src/(public)/login/handler')

type Request = Parameters<typeof login.actions.challenge>[0]
type Response = Parameters<typeof login.actions.verify>[1]

let addresses = 0

// Each call gets a fresh address so the per-address rate limit never couples
// one test to another.
const request = (body: unknown = {}, params: Record<string, string> = {}) => ({
	body,
	params,
	headers: { 'user-agent': 'vitest' },
	socket: { remoteAddress: `10.9.${Math.floor(addresses / 250)}.${++addresses % 250}` },
}) as unknown as Request

const response = () => ({ setHeader() { /* cookie sink */ } }) as unknown as Response

const failure = async (work: Promise<unknown>) => {
	try {
		await work
	} catch (error) {
		return error as { status?: number; message?: string }
	}
	throw new Error('expected the action to refuse')
}

beforeAll(async () => {
	await migrate(db())
})

test('the login challenge is a discoverable-credential ceremony for the configured party', async () => {
	const options = await login.actions.challenge(request()) as {
		challenge: string
		rpId: string
		allowCredentials: unknown[]
	}

	expect(options.rpId).toBe('localhost')
	expect(options.allowCredentials).toEqual([])
	expect(options.challenge).toMatch(/^[A-Za-z0-9_-]{40,}$/)

	const row = await db()
		.selectFrom('challenges')
		.select(['kind', 'user'])
		.executeTakeFirstOrThrow()
	expect(row).toEqual({ kind: 'authenticate', user: null })
})

test('a failed sign-in is the same failure whatever the reason', async () => {
	const refused = await failure(login.actions.verify(request({ id: 42, clientDataJSON: '!!' }), response()))

	expect(refused.message).toBe('Sign-in failed')
	expect(refused.status).toBe(401)
})

test('claiming mints a registration ceremony against the created account', async () => {
	const plain = await invite.create({ role: 'owner', name: 'The Owner' })
	const options = await claim.actions.challenge(request(
		{ name: 'Cris', email: 'owner@claim.dev' },
		{ token: plain },
	)) as { rp: { id: string }; user: { id: string; name: string; displayName: string }; challenge: string }

	expect(options.rp.id).toBe('localhost')
	expect(options.user.name).toBe('owner@claim.dev')
	expect(options.user.displayName).toBe('Cris')

	// The challenge was issued for the account the acceptance created, so a
	// later verify cannot register the credential anywhere else.
	const minted = await db()
		.selectFrom('challenges')
		.innerJoin('users', 'users.id', 'challenges.user')
		.select(['challenges.kind', 'users.email'])
		.where('challenges.kind', '=', 'register')
		.executeTakeFirstOrThrow()
	expect(minted.email).toBe('owner@claim.dev')
})

test('a spent or foreign token refuses the ceremony by name', async () => {
	const refused = await failure(claim.actions.challenge(request(
		{ name: '', email: 'nobody@claim.dev' },
		{ token: 'not-a-token' },
	)))

	expect(refused.message).toBe('Invalid or expired invitation')
	expect(refused.status).toBe(400)

	const verify = await failure(claim.actions.verify(request({}, { token: 'not-a-token' }), response()))
	expect(verify.message).toBe('Invalid or expired invitation')
})

test('a failed registration is uniform too, and leaves the window open', async () => {
	const plain = await invite.create({ role: 'owner' })
	await claim.actions.challenge(request({ name: 'A', email: 'window@claim.dev' }, { token: plain }))

	const refused = await failure(claim.actions.verify(request({ id: 'garbage' }, { token: plain }), response()))
	expect(refused.message).toBe('Registration failed')
	expect(refused.status).toBe(400)

	// The account exists, no credential landed: the same token still claims.
	expect((await invite.get(plain))?.user).toBeTypeOf('number')
})

test('the email is validated before anything is accepted', async () => {
	const plain = await invite.create({ role: 'owner' })
	const refused = await failure(claim.actions.challenge(request(
		{ name: '', email: 'not-an-email' },
		{ token: plain },
	)))

	expect(refused.status).toBe(400)
	expect(await invite.get(plain)).not.toBeNull()
})
