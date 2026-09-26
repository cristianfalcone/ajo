// Exercise the admin's credential and App boundaries with real auth middleware.
// Synthetic /api requests exercise bearer identity; page routes go through the
// real kit router, where only the session cookie authenticates.

import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import type { Request, Response } from 'ajo-kit'
import { afterAll, beforeAll, beforeEach, expect, test, vi } from 'vitest'
import { migrate } from './database'
import * as deploy from '../db/migrations/0004_deploy'

const dir = mkdtempSync(join(tmpdir(), 'admin-tokens-'))
const at = (path: string) => { mkdirSync(dirname(join(dir, path)), { recursive: true }); return join(dir, path) }
const wire = at('ops/requests')
writeFileSync(wire, '')
const names = ['demo', 'staging.demo', 'abc123.demo', 'blog', 'staging.blog', 'demo-other']
writeFileSync(at('state/apps/apps.tsv'), [
	'schema\tajo.apps.state/v2', 'generated\t1786200000', 'result\tready', 'reason\t',
	...names.map(name => `app\t${name}\tlocalhost/${name}:v1\trunning\t2026-08-19 08:00:00 +0000 UTC\tUp 1 hour\t51200\t900`),
	'',
].join('\n'))
writeFileSync(at('state/host.tsv'), [
	'schema\tajo.hostimage.state/v1', 'result\tready', 'host_key_type\ted25519',
	'host_key_fingerprint\tSHA256:private-host-fingerprint', 'dmi_vendor\tPrivate vendor',
	'hostname\tprivate-host.example.test', 'authorized_key_count\t1', 'growth_occurred\tyes',
	'filesystem_size_bytes\t1048576', 'reason\t', '',
].join('\n'))
writeFileSync(at('state/certs/certs.tsv'), [
	'schema\tajo.certs.state/v1', 'generated\t1786200000', 'result\tready', 'reason\t',
	...['private-host.example.test', ...names.map(name => `${name}.private-host.example.test`)].map(name => `cert\t${name}\tok\tcurrent`), '',
].join('\n'))
for (const name of names) {
	writeFileSync(at(`logs/${name}/ctr.log`), `${name} private log\n`)
}

process.env.DATABASE_PATH = ':memory:'
process.env.APP_URL = 'http://localhost:8080'
process.env.AJO_TICK_MS = '3600000'
process.env.AJO_ROOT = dir

const database = await import('ajo-kit/database')
database.connect(':memory:')
const { db } = await import('../src/data')
await import('../src/wares')
const auth = await import('ajo-kit-auth')
const tokens = await import('../src/(app)/account/tokens/handler')
const scope = await import('../src/scope')
const host = await import('../src/(app)/handler')
const detail = await import('../src/(app)/apps/[name]/handler')

const response = () => ({ setHeader: vi.fn() }) as unknown as Response
const request = (path = '/account/tokens', headers: Record<string, string> = {}, body: unknown = {}): Request => ({
	path, originalUrl: path, method: 'POST', headers, body, params: {}, socket: {}, track: vi.fn(),
}) as unknown as Request

const authenticate = async (req: Request) => {
	const next = vi.fn()
	await auth.wares.session()(req, response(), next)
	expect(next).toHaveBeenCalledOnce()
	return req
}

const browser = async (user: number, body: unknown = {}) => {
	const plain = await auth.session.create(user)
	const res = response()
	auth.cookie.write(res, plain)
	const cookie = String(vi.mocked(res.setHeader).mock.calls[0]![1]).split(';')[0]!
	return authenticate(request('/account/tokens', { cookie }, body))
}

const bearer = (plain: string) => authenticate(request('/api/probe', { authorization: `Bearer ${plain}` }))
const create = async (user: number, body: unknown) => {
	const context = { emit: vi.fn() }
	const result = await tokens.actions.create(await browser(user, body), response(), context)
	return { ...result, context }
}
const count = async () => Number((await db().selectFrom('tokens').select(eb => eb.fn.countAll().as('total')).executeTakeFirstOrThrow()).total)

// The real kit router over the admin's own wares and handlers.
const { create: server } = await import('ajo-kit/server')
const blank = async () => ({ default: () => null })
const handle = await server(() => '', {
	routes: Object.fromEntries(['layout', 'page', 'apps/[name]/page', 'account/tokens/page', 'account/profile/page'].map(route => [`/src/(app)/${route}.tsx`, blank])),
	handlers: {
		'/src/(app)/handler.ts': () => import('../src/(app)/handler'),
		'/src/(app)/apps/[name]/handler.ts': () => import('../src/(app)/apps/[name]/handler'),
		'/src/(app)/account/tokens/handler.ts': () => import('../src/(app)/account/tokens/handler'),
		'/src/(app)/account/profile/handler.ts': () => import('../src/(app)/account/profile/handler'),
	},
	wares: {
		'/src/wares.ts': () => import('../src/wares'),
		'/src/(app)/wares.ts': () => import('../src/(app)/wares'),
	},
})
const fetch = async (method: string, target: string, headers: Record<string, string>, body?: unknown) => {
	const [path, query] = target.split('?')
	const response = await handle({
		method, target, path, originalUrl: target, params: {}, query: query ? { [query]: '' } : {}, body,
		headers: { accept: 'application/json', ...headers },
		read: async () => new Uint8Array(),
	} as unknown as Request)
	return { status: response.statusCode, body: JSON.parse(String(response.body)) }
}

let owner: number
let developer: number
let crew: number
let role: number
let operate: number

beforeAll(async () => {
	await migrate(db())
	role = (await db().selectFrom('roles').select('id').where('name', '=', 'developer').executeTakeFirstOrThrow()).id
	operate = (await db().insertInto('roles').values({ id: 10001, name: 'operate-only', abilities: '["apps:operate"]' }).returning('id').executeTakeFirstOrThrow()).id
})

beforeEach(async () => {
	await db().deleteFrom('teams').execute()
	await db().deleteFrom('users').execute()
	await db().updateTable('roles').set({ abilities: '["apps:operate","apps:deploy"]' }).where('id', '=', role).execute()
	await db().updateTable('roles').set({ abilities: '["*"]' }).where('name', '=', 'owner').execute()
	owner = (await db().insertInto('users').values({ email: 'owner@tokens.test', name: 'Owner', password: null, verified: null }).returning('id').executeTakeFirstOrThrow()).id
	developer = (await db().insertInto('users').values({ email: 'developer@tokens.test', name: 'Developer', password: null, verified: null }).returning('id').executeTakeFirstOrThrow()).id
	const ownerRole = await db().selectFrom('roles').select('id').where('name', '=', 'owner').executeTakeFirstOrThrow()
	await db().insertInto('members').values({ user: owner, role: ownerRole.id }).execute()
	crew = await auth.team.create('demo-and-blog')
	await auth.team.join(crew, developer, role)
	await auth.team.claim(crew, 'app:demo')
	await auth.team.claim(crew, 'app:blog')
	writeFileSync(wire, '')
})

afterAll(() => rmSync(dir, { recursive: true, force: true }))

test('creation fixes the owner, exact App, deploy permission and 90-day lifetime', async () => {
	const before = Date.now()
	const minted = await create(developer, {
		name: 'Demo CI', app: 'demo', user: owner, abilities: ['*'], subject: null, ttl: null,
	})
	const after = Date.now()
	const stored = await db().selectFrom('tokens').select(['id', 'user', 'name', 'abilities', 'subject', 'expiry']).executeTakeFirstOrThrow()
	expect(stored).toMatchObject({ id: auth.session.hash(minted.token), user: developer, name: 'Demo CI', abilities: '["apps:deploy"]', subject: 'app:demo' })
	const expiry = Date.parse(stored.expiry!)
	expect(expiry).toBeGreaterThanOrEqual(before + 90 * 24 * 60 * 60 * 1000)
	expect(expiry).toBeLessThanOrEqual(after + 90 * 24 * 60 * 60 * 1000)
	expect(minted.context.emit).toHaveBeenCalledExactlyOnceWith(`tokens:${developer}`)
	const req = await bearer(minted.token)
	expect(req.token).toEqual({ id: stored.id, subject: 'app:demo', abilities: ['apps:deploy'] })
	await expect(auth.admit(req, 'app:demo', 'apps:deploy')).resolves.toBeUndefined()
	await expect(auth.admit(req, 'app:blog', 'apps:deploy')).rejects.toMatchObject({ status: 403 })
})

test('loaders list only the caller metadata, never plaintext or stored ability JSON', async () => {
	const mine = await create(developer, { name: 'My CI', app: 'demo' })
	const foreign = await create(owner, { name: 'Owner CI', app: 'blog' })
	await bearer(mine.token)
	const req = await browser(developer)
	const data = await tokens.page(req)
	expect(data.tokens).toHaveLength(1)
	expect(data.tokens[0]).toMatchObject({ id: auth.session.hash(mine.token), name: 'My CI', subject: 'app:demo' })
	expect(data.tokens[0]!.last).not.toBeNull()
	expect(Object.keys(data.tokens[0]!).sort()).toEqual(['created', 'expiry', 'id', 'last', 'name', 'subject'])
	expect(JSON.stringify(data)).not.toContain(mine.token)
	expect(JSON.stringify(data)).not.toContain(foreign.token)
	expect(JSON.stringify(data)).not.toContain(auth.session.hash(foreign.token))
	expect(req.track).toHaveBeenCalledWith(`tokens:${developer}`)
})

test('App suggestions reflect deploy grants and canonical inventory names', async () => {
	expect((await tokens.page(await browser(owner))).apps.slice().sort()).toEqual(['blog', 'demo', 'demo-other'])
	expect((await tokens.page(await browser(developer))).apps.slice().sort()).toEqual(['blog', 'demo'])
	await auth.team.claim(crew, 'app:new-app')
	await auth.team.claim(crew, 'app:staging.demo')
	await auth.team.claim(crew, 'app:')
	await auth.team.claim(crew, 'other:demo')
	expect((await tokens.page(await browser(developer))).apps.slice().sort()).toEqual(['blog', 'demo', 'new-app'])
	await auth.team.join(crew, developer, operate)
	expect((await tokens.page(await browser(developer))).apps).toEqual([])
	await expect(create(developer, { name: 'No deploy grant', app: 'demo' })).rejects.toMatchObject({ status: 403 })
	await expect(create(owner, { name: 'A new App', app: 'not-created-yet' })).resolves.toHaveProperty('token')
})

test.each(['', 'staging.demo', 'Demo', 'demo/other', '-demo', 'demo-', 'a.b.c', 'a'.repeat(33)])('creation rejects non-base App %j', async app => {
	await expect(create(owner, { name: 'Invalid target', app })).rejects.toMatchObject({ status: 400 })
	expect(await count()).toBe(0)
})

test('another App and an empty token name cannot create a credential', async () => {
	await expect(create(developer, { name: 'Foreign', app: 'demo-other' })).rejects.toMatchObject({ status: 403 })
	await expect(create(owner, { name: '  ', app: 'demo' })).rejects.toMatchObject({ status: 400 })
	expect(await count()).toBe(0)
})

// The (app) group ware is the one guard for account pages and actions: the
// handlers below it read the session user without guarding again.
test('account pages and actions redirect a request without a session', async () => {
	const existing = await create(owner, { name: 'Existing', app: 'demo' })
	const initial = await count()
	const origin = { host: 'localhost:8080', origin: 'http://localhost:8080' }
	const body = { name: 'Escalated', app: 'blog', id: auth.session.hash(existing.token) }
	for (const [method, target] of [['GET', '/account/tokens'], ['GET', '/account/profile'], ['POST', '/account/tokens?/create'], ['POST', '/account/tokens?/revoke'], ['POST', '/account/profile?/name']] as const) {
		expect(await fetch(method, target, origin, body)).toEqual({ status: 200, body: { redirect: '/login' } })
	}
	expect(await count()).toBe(initial)
	expect(await auth.token.validate(existing.token)).not.toBeNull()
	expect((await db().selectFrom('users').select('name').where('id', '=', owner).executeTakeFirstOrThrow()).name).toBe('Owner')

	const cookie = (await browser(developer)).headers.cookie as string
	const [, mine] = (await fetch('GET', '/account/tokens', { cookie })).body.data
	expect(mine.apps).toEqual(['blog', 'demo'])
})

test('revocation requires a full owned id, emits after removal, and removes authentication', async () => {
	const mine = await create(developer, { name: 'Mine', app: 'demo' })
	const foreign = await create(owner, { name: 'Foreign', app: 'demo' })
	const id = auth.session.hash(mine.token)
	const context = { emit: vi.fn() }
	await expect(tokens.actions.revoke(await browser(owner, { id }), response(), context)).rejects.toMatchObject({ status: 404 })
	await expect(tokens.actions.revoke(await browser(developer, { id: auth.session.hash(foreign.token) }), response(), context)).rejects.toMatchObject({ status: 404 })
	await expect(tokens.actions.revoke(await browser(developer, { id: '0'.repeat(64) }), response(), context)).rejects.toMatchObject({ status: 404 })
	await expect(tokens.actions.revoke(await browser(developer, { id: id.slice(0, 12) }), response(), context)).rejects.toMatchObject({ status: 400 })
	expect(context.emit).not.toHaveBeenCalled()
	expect((await bearer(mine.token)).user?.id).toBe(developer)
	await tokens.actions.revoke(await browser(developer, { id }), response(), context)
	expect(context.emit).toHaveBeenCalledExactlyOnceWith(`tokens:${developer}`)
	expect((await bearer(mine.token)).user).toBeUndefined()
	expect((await bearer(foreign.token)).user?.id).toBe(owner)
})

test('cookie visibility keeps the existing global and team behavior', async () => {
	expect(await scope.held(await browser(owner))).toBeUndefined()
	expect(await scope.held(await browser(developer))).toEqual(new Set(['blog', 'demo']))
})

test('the global Host payload reaches only the global grant; a scoped cookie gets its Apps and URLs', async () => {
	const ownerPage = await host.page(await browser(owner))
	expect(ownerPage.host?.kind).toBe('ok')
	expect(ownerPage.self?.name).toBeTruthy()
	expect(await host.head(await browser(owner))).toEqual({ title: 'Host · private-host.example.test' })

	const req = await browser(developer)
	const scoped = await host.page(req)
	expect(Object.keys(scoped).sort()).toEqual(['alerts', 'apps', 'certs', 'operable', 'ops', 'ports', 'site'])
	expect(scoped.site).toBe('private-host.example.test')
	expect(scoped.apps.kind === 'ok' && scoped.apps.record.rows.map(app => app.name)).toEqual(['demo', 'staging.demo', 'abc123.demo', 'blog', 'staging.blog'])
	expect(JSON.stringify(scoped)).not.toMatch(/private-host-fingerprint|Private vendor|1048576/)
	expect(await host.head(req)).toEqual({ title: 'Host' })

	const view = await detail.page({ ...req, params: { name: 'staging.demo' } })
	expect(view.site).toBe('private-host.example.test')
	expect(view.certs.kind === 'ok' && view.certs.record.rows.map(row => row.name)).toEqual([
		'demo.private-host.example.test', 'staging.demo.private-host.example.test', 'abc123.demo.private-host.example.test',
		'blog.private-host.example.test', 'staging.blog.private-host.example.test',
	])
	await expect(detail.page({ ...req, params: { name: 'demo-other' } })).rejects.toMatchObject({ status: 404 })
})

test('page routes ignore bearers: no cookie redirects, a cookie keeps its own identity', async () => {
	const global = await auth.token.create(owner, 'Global', ['*'])
	const cookie = (await browser(developer)).headers.cookie as string
	for (const target of ['/', '/apps/demo', '/apps/demo-other']) {
		expect(await fetch('GET', target, { authorization: `Bearer ${global}` })).toEqual({ status: 200, body: { redirect: '/login' } })
	}
	const initial = await count()
	expect(await fetch('POST', '/account/tokens?/create', { host: 'localhost:8080', origin: 'http://localhost:8080', authorization: `Bearer ${global}` }, { name: 'Escalated', app: 'blog' })).toEqual({ status: 200, body: { redirect: '/login' } })
	expect(await count()).toBe(initial)

	const shell = await fetch('GET', '/', { cookie, authorization: `Bearer ${global}` })
	expect(shell.status).toBe(200)
	const [layout, data] = shell.body.data
	expect(layout.user.name).toBe('Developer')
	expect(data).not.toHaveProperty('host')
	expect(shell.body.head.title).toBe('Host')
	expect(data.apps.record.rows.map((app: { name: string }) => app.name)).not.toContain('demo-other')
	expect((await fetch('GET', '/apps/demo', { cookie, authorization: `Bearer ${global}` })).status).toBe(200)
	expect((await fetch('GET', '/apps/demo-other', { cookie, authorization: `Bearer ${global}` })).status).toBe(404)
})

test.each(['membership', 'claim', 'role', 'grant', 'team'] as const)('the next request loses bearer visibility after %s removal', async removal => {
	const minted = await create(developer, { name: 'Losing authority', app: 'demo' })
	await expect(auth.admit(await bearer(minted.token), 'app:demo', 'apps:deploy')).resolves.toBeUndefined()
	if (removal === 'membership') await auth.team.leave(crew, developer)
	if (removal === 'claim') await auth.team.release(crew, 'app:demo')
	if (removal === 'role') await auth.team.join(crew, developer, operate)
	if (removal === 'grant') await db().updateTable('roles').set({ abilities: '["apps:operate"]' }).where('id', '=', role).execute()
	if (removal === 'team') await auth.team.remove(crew)
	const req = await bearer(minted.token)
	expect(req.user?.id).toBe(developer)
	await expect(auth.admit(req, 'app:demo', 'apps:deploy')).rejects.toMatchObject({ status: 403 })
})

test('global grant removal is reflected in the next scoped Owner request', async () => {
	const minted = await create(owner, { name: 'Owner CI', app: 'demo' })
	await db().updateTable('roles').set({ abilities: '[]' }).where('name', '=', 'owner').execute()
	await expect(auth.admit(await bearer(minted.token), 'app:demo', 'apps:deploy')).rejects.toMatchObject({ status: 403 })
})

test('the deploy migration adds and removes only its own grant', async () => {
	await db().updateTable('roles').set({ abilities: '["apps:operate","custom:grant"]' }).where('id', '=', role).execute()
	const grants = async () => JSON.parse((await db().selectFrom('roles').select('abilities').where('id', '=', role).executeTakeFirstOrThrow()).abilities)
	await deploy.up(db())
	await deploy.up(db())
	expect((await grants()).sort()).toEqual(['apps:deploy', 'apps:operate', 'custom:grant'])
	await deploy.down(db())
	expect((await grants()).sort()).toEqual(['apps:operate', 'custom:grant'])
	const ownerRole = await db().selectFrom('roles').select('abilities').where('name', '=', 'owner').executeTakeFirstOrThrow()
	expect(JSON.parse(ownerRole.abilities)).toEqual(['*'])
})
