import type { Request } from 'ajo-kit'
import { beforeEach, expect, test, vi } from 'vitest'
import { res, session, setup } from './helpers'

process.env.APP_URL = 'http://localhost:8080'
const db = await setup()
const auth = await import('ajo-kit-auth')
const handler = await import('../src/(app)/account/profile/handler')

const browser = (user: number, body: unknown = {}) => session(user, { path: '/account/profile', originalUrl: '/account/profile', method: 'POST', headers: { host: 'localhost:8080' }, body, params: {}, track: vi.fn() } as unknown as Request)

let owner: number
let developer: number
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
	const result = await handler.actions.name(await browser(developer, { name: '  Changed  ', user: owner }), res(), context)
	expect(result).toEqual({ success: true, name: 'Changed' })
	expect((await db().selectFrom('users').select('name').where('id', '=', developer).executeTakeFirstOrThrow()).name).toBe('Changed')
	expect((await db().selectFrom('users').select('name').where('id', '=', owner).executeTakeFirstOrThrow()).name).toBe('Owner')
	expect(context.emit).toHaveBeenCalledWith([`profile:${developer}`, `user:${developer}`, 'people'])
})

test('cookie name mutation requires the configured origin CSRF proof', async () => {
	const req = await browser(owner, { name: 'Changed' })
	expect(() => auth.wares.csrf(req, res(), vi.fn())).toThrow()
	req.headers.origin = 'https://foreign.test'
	expect(() => auth.wares.csrf(req, res(), vi.fn())).toThrow()
	req.headers.origin = 'http://localhost:8080'
	const next = vi.fn()
	auth.wares.csrf(req, res(), next)
	expect(next).toHaveBeenCalledOnce()
	await handler.actions.name(req, res(), { emit: vi.fn() })
	expect((await db().selectFrom('users').select('name').where('id', '=', owner).executeTakeFirstOrThrow()).name).toBe('Changed')
})
