import type { Request, Response } from 'ajo-kit'
import { beforeAll, beforeEach, expect, test, vi } from 'vitest'
import { migrate } from './database'

process.env.DATABASE_PATH = ':memory:'
process.env.APP_URL = 'http://localhost:8080'
const database = await import('ajo-kit/database')
database.connect(':memory:')
const { db } = await import('../src/data')
await import('../src/wares')
const auth = await import('ajo-kit-auth')
const handler = await import('../src/(app)/account/profile/handler')
const { default: wares } = await import('../src/(app)/account/wares')

const response = () => ({ setHeader: vi.fn() }) as unknown as Response
const base = (): Request => ({ path: '/account/profile', originalUrl: '/account/profile', method: 'POST', headers: {}, body: {}, params: {}, track: vi.fn() }) as unknown as Request
const identity = async (req: Request) => { await auth.wares.session()(req, response(), vi.fn()); return req }
const browser = async (user: number, body: unknown = {}, authorization?: string) => {
	const plain = await auth.session.create(user)
	const res = response()
	auth.cookie.write(res, plain)
	const cookie = String(vi.mocked(res.setHeader).mock.calls[0]![1]).split(';')[0]!
	return identity({ ...base(), body, headers: { host: 'localhost:8080', cookie, ...(authorization && { authorization }) } })
}
const bearer = (plain: string) => identity({ ...base(), path: '/api/probe', headers: { authorization: `Bearer ${plain}` } })

let owner: number
let developer: number
beforeAll(async () => { await migrate(db()) })
beforeEach(async () => {
	await db().deleteFrom('users').execute()
	owner = (await db().insertInto('users').values({ email: 'owner@profile.test', name: 'Owner', password: null }).returning('id').executeTakeFirstOrThrow()).id
	developer = (await db().insertInto('users').values({ email: 'dev@profile.test', name: 'Developer', password: null }).returning('id').executeTakeFirstOrThrow()).id
	const ownerRole = await db().selectFrom('roles').select('id').where('name', '=', 'owner').executeTakeFirstOrThrow()
	const developerRole = await db().selectFrom('roles').select('id').where('name', '=', 'developer').executeTakeFirstOrThrow()
	await db().insertInto('members').values([{ user: owner, role: ownerRole.id }, { user: developer, role: developerRole.id }]).execute()
})

test('profile reads only the signed-in account and its resolved roles', async () => {
	const req = await browser(developer)
	const data = await handler.page(req)
	expect(data).toEqual({ user: { name: 'Developer', email: 'dev@profile.test', roles: ['developer'] } })
	expect(JSON.stringify(data)).not.toContain('owner@profile.test')
	expect(req.track).toHaveBeenCalledWith([`profile:${developer}`, `user:${developer}`])
})

test('name update binds the row to the session identity and emits after the write', async () => {
	const context = { emit: vi.fn() }
	const result = await handler.actions.name(await browser(developer, { name: '  Changed  ', user: owner }), response(), context)
	expect(result).toEqual({ success: true, name: 'Changed' })
	expect((await db().selectFrom('users').select('name').where('id', '=', developer).executeTakeFirstOrThrow()).name).toBe('Changed')
	expect((await db().selectFrom('users').select('name').where('id', '=', owner).executeTakeFirstOrThrow()).name).toBe('Owner')
	expect(context.emit).toHaveBeenCalledWith([`profile:${developer}`, `user:${developer}`, 'people'])
})

test('profile entry points refuse bearer and mixed identities before database writes', async () => {
	const plain = await auth.token.create(owner, 'Broad', ['*'])
	const mixed = await bearer(plain)
	mixed.session = (await browser(owner)).session
	const callers = [base(), await bearer(plain), mixed, await browser(owner, {}, `Bearer ${plain}`), await browser(owner, {}, 'Bearer invalid')]
	for (const req of callers) {
		await expect(handler.page(req)).rejects.toHaveProperty('status')
		await expect(handler.actions.name({ ...req, body: { name: 'Escalated' } }, response(), { emit: vi.fn() })).rejects.toHaveProperty('status')
		expect(() => wares[0]!(req, response(), vi.fn())).toThrow()
	}
	expect((await db().selectFrom('users').select('name').where('id', '=', owner).executeTakeFirstOrThrow()).name).toBe('Owner')
})

test('cookie name mutation requires the configured origin CSRF proof', async () => {
	const req = await browser(owner, { name: 'Changed' })
	expect(() => auth.wares.csrf(req, response(), vi.fn())).toThrow()
	req.headers.origin = 'https://foreign.test'
	expect(() => auth.wares.csrf(req, response(), vi.fn())).toThrow()
	req.headers.origin = 'http://localhost:8080'
	const next = vi.fn()
	auth.wares.csrf(req, response(), next)
	expect(next).toHaveBeenCalledOnce()
	await handler.actions.name(req, response(), { emit: vi.fn() })
	expect((await db().selectFrom('users').select('name').where('id', '=', owner).executeTakeFirstOrThrow()).name).toBe('Changed')
})
