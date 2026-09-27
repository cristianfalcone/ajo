// The ceremony actions at the handler level: what the admin adds on top of
// the auth package. The cryptographic ceremonies themselves are the package's
// tested ground — what belongs to this App is the invitation dance around
// registration, the uniformity of its failures (a refusal reason names server
// internals, so none may leave), and the relying-party configuration.

import { createHash, generateKeyPairSync, randomBytes } from 'node:crypto'
import { expect, test } from 'vitest'
import { setup } from './helpers'

// Configures the relying party: the same module the server composes in front
// of every route.
const db = await setup()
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
	remoteAddress: `10.9.${Math.floor(addresses / 250)}.${++addresses % 250}`,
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

// Every attempt from an address counts, refused ones included, and the sixth
// inside the window is refused before it reaches the invitation or the store.
test('a sixth attempt from one address is refused', async () => {
	const from = (address: string, body: unknown = {}, params: Record<string, string> = {}) =>
		({ ...request(body, params), remoteAddress: address }) as Request

	for (let attempt = 0; attempt < 5; attempt++) {
		expect((await failure(claim.actions.challenge(from('10.8.0.1', { email: 'x@claim.dev' }, { token: 'not-a-token' })))).status).toBe(400)
		await login.actions.challenge(from('10.8.0.2'))
	}

	const claimed = await failure(claim.actions.challenge(from('10.8.0.1', { email: 'x@claim.dev' }, { token: 'not-a-token' })))
	const signed = await failure(login.actions.challenge(from('10.8.0.2')))

	expect(claimed).toMatchObject({ status: 429, message: 'Too many attempts. Try again later.' })
	expect(signed).toMatchObject({ status: 429, message: 'Too many attempts. Try again later.' })
})

// A software ES256 authenticator: what a platform passkey returns from
// navigator.credentials.create() with a fresh P-256 key. It sets the presence
// flag, and the verification flag only when a PIN or biometric was asked.
const url = (value: Uint8Array) => Buffer.from(value).toString('base64url')
const head = (major: number, length: number) => length < 24
	? Buffer.from([(major << 5) | length])
	: Buffer.from([(major << 5) | 24, length])
const text = (value: string) => Buffer.concat([head(3, value.length), Buffer.from(value)])
const bytes = (value: Uint8Array) => Buffer.concat([head(2, value.length), value])
const int = (value: number) => value >= 0 ? head(0, value) : head(1, -1 - value)

const authenticator = (challenge: string, verified = true) => {
	const { publicKey } = generateKeyPairSync('ec', { namedCurve: 'prime256v1' })
	const { x, y } = publicKey.export({ format: 'jwk' }) as { x: string; y: string }
	const id = randomBytes(32)
	const key = Buffer.concat([head(5, 5),
		int(1), int(2), int(3), int(-7), int(-1), int(1),
		int(-2), bytes(Buffer.from(x, 'base64url')), int(-3), bytes(Buffer.from(y, 'base64url'))])
	const data = Buffer.alloc(55)
	createHash('sha256').update('localhost').digest().copy(data, 0)
	data.writeUInt8(0x01 | (verified ? 0x04 : 0) | 0x40, 32)
	data.writeUInt16BE(id.length, 53)
	const client = JSON.stringify({ type: 'webauthn.create', challenge, origin: 'http://localhost:8080', crossOrigin: false })
	return {
		id: url(id),
		clientDataJSON: url(Buffer.from(client)),
		attestationObject: url(Buffer.concat([head(5, 3),
			text('fmt'), text('none'), text('attStmt'), head(5, 0),
			text('authData'), bytes(Buffer.concat([data, id, key]))])),
		transports: ['internal'],
	}
}

// The window stays open while the account has no credential, so the claim
// link can start two ceremonies (two tabs, a retry, whoever else holds the
// link). Whichever finishes first closes the window; the other must not add
// a second credential or open a second session.
test('two ceremonies for one invitation register one credential and open one session', async () => {
	const plain = await invite.create({ role: 'owner' })
	const input = { name: 'Twice', email: 'twice@claim.dev' }
	const first = await claim.actions.challenge(request(input, { token: plain })) as { challenge: string; user: { id: string } }
	const second = await claim.actions.challenge(request(input, { token: plain })) as { challenge: string; user: { id: string } }
	const user = (await invite.get(plain))!.user!

	expect(first.user.id).not.toBe(second.user.id)

	const results = await Promise.allSettled([first, second].map(options =>
		claim.actions.verify(request(authenticator(options.challenge), { token: plain }), response())))

	expect(results.map(result => result.status).sort()).toEqual(['fulfilled', 'rejected'])
	expect(results.find(result => result.status === 'fulfilled')).toMatchObject({ value: { redirect: '/' } })
	expect(results.find(result => result.status === 'rejected')).toMatchObject({ reason: { status: 400 } })
	expect(await db().selectFrom('credentials').select('user').where('user', '=', user).execute()).toHaveLength(1)
	expect(await db().selectFrom('sessions').select('user').where('user', '=', user).execute()).toHaveLength(1)
	expect(await invite.get(plain)).toBeNull()
})

// Owner accounts administer the host, so a touch alone is not enough: a
// presence-only authenticator is refused and the window stays open.
test('a presence-only passkey cannot claim', async () => {
	const plain = await invite.create({ role: 'owner' })
	const options = await claim.actions.challenge(request({ name: '', email: 'touch@claim.dev' }, { token: plain })) as { challenge: string }

	const refused = await failure(claim.actions.verify(request(authenticator(options.challenge, false), { token: plain }), response()))
	expect(refused.message).toBe('Registration failed')
	expect((await invite.get(plain))?.user).toBeTypeOf('number')
})
