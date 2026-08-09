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
const invite = await import('../src/invite')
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

beforeAll(async () => {
	await migrate(db())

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
	await invite.revoke(invite.identity(spent))
	await invite.create({ role: 'developer', ttl: -1000 })

	const data = await people.page(request())

	const owner = data.accounts.find(person => person.email === 'owner@people.dev')
	expect(owner).toMatchObject({ name: 'The Owner', role: 'owner', passkeys: 1 })

	expect(data.invitations.map(pending => pending.id)).toContain(invite.identity(live))
	expect(data.invitations.map(pending => pending.id)).not.toContain(invite.identity(spent))
	expect(data.invitations.every(pending => pending.expiry >= new Date().toISOString())).toBe(true)
})

test('minting returns the token exactly once, and an unknown role cannot be invited into existence', async () => {
	const minted = await people.actions.invite(request({ name: ' Ana ', role: 'developer' }), respond, context) as { token: string }

	expect(minted.token).toMatch(/^ajoinv_/)
	expect((await invite.get(minted.token))?.role).toBe('developer')

	const refused = await failure(people.actions.invite(request({ name: '', role: 'root' }), respond, context))
	expect(refused.status).toBe(400)
	expect(refused.message).toBe('Unknown role')
})

test('revoking a pending invitation kills its token', async () => {
	const minted = await people.actions.invite(request({ name: '', role: 'developer' }), respond, context) as { token: string }

	await people.actions.revoke(request({ id: invite.identity(minted.token) }), respond, context)

	expect(await invite.get(minted.token)).toBeNull()
})

test('the rendered screen never carries a token: not in rows, not anywhere', async () => {
	const minted = await people.actions.invite(request({ name: 'Band Check', role: 'developer' }), respond, context) as { token: string }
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
