// People: the loader's projection of accounts and pending invitations, the
// two writes it allows, the ability gate in front of all of it — and the
// property the screen is built around: the plaintext token exists only in
// the invite action's response. A loader that ever carried it would put a
// credential in every SSE payload; the SSR assertion pins that door shut.

import { render } from 'ajo/html'
import { beforeAll, expect, test } from 'vitest'
import { migrate } from './database'

process.env.DATABASE_PATH = ':memory:'
process.env.AJO_TICK_MS = '3600000'

const database = await import('ajo-kit/database')
database.connect(':memory:')
const { db } = await import('../src/data')
await import('../src/wares')

const { invite, session, team } = await import('ajo-kit-auth')
const people = await import('../src/(app)/people/handler')
const { default: wares } = await import('../src/(app)/people/wares')
const { default: Screen } = await import('../src/(app)/people/page')

type Request = Parameters<typeof people.page>[0]

const request = (body: unknown = {}) => ({ body, headers: {}, socket: {} }) as unknown as Request
const context = { emit: () => { /* topic sink */ } }
const respond = {} as never

const failure = async (work: Promise<unknown>) => {
	try {
		await work
	} catch (error) {
		return error as { status?: number; message?: string }
	}
	throw new Error('expected a refusal')
}

let crew: number

beforeAll(async () => {
	await migrate(db())
	crew = await team.create('platform')

	const created = await db()
		.insertInto('users')
		.values({ email: 'owner@people.dev', name: 'The Owner', password: null, verified: null })
		.returning('id')
		.executeTakeFirstOrThrow()
	const role = await db().selectFrom('roles').select('id').where('name', '=', 'owner').executeTakeFirstOrThrow()
	await db().insertInto('members').values({ user: created.id, role: role.id }).execute()
	await db()
		.insertInto('credentials')
		.values({
			id: 'people-credential', user: created.id, handle: 'h', key: 'k', alg: -7,
			counter: 0, transports: null, verified: null, eligible: 0, backed: 0, last: null,
		})
		.execute()
})

test('the gate: people:manage passes, an empty ability set is refused by the kit', async () => {
	const next = () => { /* reached only when admitted */ }

	expect(() => wares[0]!({ user: { id: 1, abilities: ['*'] } } as never, {} as never, next)).not.toThrow()

	try {
		wares[0]!({ user: { id: 2, abilities: [] } } as never, {} as never, next)
		throw new Error('expected a refusal')
	} catch (error) {
		expect((error as { status?: number }).status).toBe(403)
	}
})

test('the loader projects accounts with role and passkey count, and only live invitations', async () => {
	const live = await invite.create({ role: 'developer', name: 'For Lucía' })
	const spent = await invite.create({ role: 'developer' })
	await invite.revoke(session.hash(spent))
	await invite.create({ role: 'developer', ttl: -1000 })

	const data = await people.page(request())

	const owner = data.accounts.find(person => person.email === 'owner@people.dev')
	expect(owner).toMatchObject({ name: 'The Owner', role: 'owner', passkeys: 1 })

	expect(data.invitations.map(pending => pending.id)).toContain(session.hash(live))
	expect(data.invitations.map(pending => pending.id)).not.toContain(session.hash(spent))
	expect(data.invitations.every(pending => pending.expiry >= new Date().toISOString())).toBe(true)
})

test('minting returns the token exactly once, and an unknown role cannot be invited into existence', async () => {
	const minted = await people.actions.invite(request({ name: ' Ana ', role: 'developer', team: crew }), respond, context) as { token: string }

	expect(minted.token).toMatch(/^ajoinv_/)
	expect((await invite.get(minted.token))?.role).toBe('developer')

	// The card promises 24 hours; the package default is a week — the action
	// must pass the window it advertises.
	const row = await db()
		.selectFrom('invites')
		.select('expiry')
		.where('id', '=', session.hash(minted.token))
		.executeTakeFirstOrThrow()
	const hours = (Date.parse(row.expiry) - Date.now()) / (60 * 60 * 1000)
	expect(hours).toBeGreaterThan(23)
	expect(hours).toBeLessThanOrEqual(24)

	const refused = await failure(people.actions.invite(request({ name: '', role: 'root' }), respond, context))
	expect(refused.status).toBe(400)
	expect(refused.message).toBe('Unknown role')
})

// A developer exists only inside a team; the mint refuses to create a
// scopeless one, and a team the database does not hold cannot be joined
// into existence through a request body.
test('a developer invitation demands a real team; an owner one carries none', async () => {
	const scopeless = await failure(people.actions.invite(request({ name: '', role: 'developer' }), respond, context))
	expect(scopeless.status).toBe(400)
	expect(scopeless.message).toBe('A developer invitation needs a team')

	const phantom = await failure(people.actions.invite(request({ name: '', role: 'developer', team: 9999 }), respond, context))
	expect(phantom.status).toBe(400)
	expect(phantom.message).toBe('Unknown team')

	const global = await people.actions.invite(request({ name: '', role: 'owner' }), respond, context) as { token: string }
	expect((await invite.get(global.token))?.role).toBe('owner')
})

test('revoking a pending invitation kills its token', async () => {
	const minted = await people.actions.invite(request({ name: '', role: 'developer', team: crew }), respond, context) as { token: string }

	await people.actions.revoke(request({ id: session.hash(minted.token) }), respond, context)

	expect(await invite.get(minted.token)).toBeNull()
})

// The team screen: creating, claiming and releasing move through their
// actions with the App grammar enforced, and the loader carries the crews
// with members and claims for the page to render.
test('teams are created once, claim Apps by base name, and release them', async () => {
	const made = await people.actions.create(request({ name: 'ops' }), respond, context) as { id: number }
	expect(made.id).toBeGreaterThan(0)

	const twice = await failure(people.actions.create(request({ name: 'ops' }), respond, context))
	expect(twice.status).toBe(400)
	expect(twice.message).toBe('A team of that name exists')

	await people.actions.claim(request({ team: made.id, app: 'blog' }), respond, context)
	const composed = await failure(people.actions.claim(request({ team: made.id, app: 'staging.blog' }), respond, context))
	expect(composed.status).toBe(400)
	expect(composed.message).toBe('Invalid app name')
	for (const app of ['admin', 'host', 'ops', 'backup', 'bkp']) {
		const refused = await failure(people.actions.claim(request({ team: made.id, app }), respond, context))
		expect(refused.status).toBe(400)
		expect(refused.message).toBe('This App belongs to the host')
	}
	const phantom = await failure(people.actions.claim(request({ team: 9999, app: 'blog' }), respond, context))
	expect(phantom.status).toBe(400)
	expect(phantom.message).toBe('Unknown team')

	const data = await people.page(request()) as { teams: { id: number; name: string; claims: string[] }[] }
	const ops = data.teams.find(candidate => candidate.id === made.id)
	expect(ops).toBeDefined()
	expect(ops?.claims).toEqual(['app:blog'])

	await people.actions.release(request({ team: made.id, app: 'blog' }), respond, context)
	const after = await people.page(request()) as { teams: { id: number; claims: string[] }[] }
	expect(after.teams.find(candidate => candidate.id === made.id)?.claims).toEqual([])
})

test('the rendered screen never carries a token: not in rows, not anywhere', async () => {
	const minted = await people.actions.invite(request({ name: 'Band Check', role: 'developer', team: crew }), respond, context) as { token: string }
	const data = await people.page(request())

	const html = render(<Screen params={{}} loading={false} data={data} />)

	expect(html).not.toContain(minted.token)
	expect(html).not.toContain('ajoinv_')
	expect(html).toContain('Band Check')
	expect(html).toContain('>pending<')
	expect(html).toContain('>Revoke<')
	expect(html).toContain('The Owner')
	expect(html).toContain('>owner<')
})
