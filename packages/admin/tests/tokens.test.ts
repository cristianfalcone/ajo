// Exercise the admin's credential and App boundaries with real auth middleware.
// Synthetic /api requests exercise bearer identity; this slice adds no HTTP API.

import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import type { Request, Response } from 'ajo-kit'
import { afterAll, beforeAll, beforeEach, expect, test, vi } from 'vitest'
import { migrate } from './database'
import * as deploy from '../db/migrations/0004_deploy'

const dir = mkdtempSync(join(tmpdir(), 'admin-tokens-'))
const wire = join(dir, 'requests')
writeFileSync(wire, '')
const names = ['demo', 'staging.demo', 'abc123.demo', 'blog', 'staging.blog', 'demo-other']
writeFileSync(join(dir, 'apps.tsv'), [
	'schema\tajo.apps.state/v2', 'generated\t1786200000', 'result\tready', 'reason\t',
	...names.map(name => `app\t${name}\tlocalhost/${name}:v1\trunning\t2026-08-19 08:00:00 +0000 UTC\tUp 1 hour\t51200\t900`),
	'',
].join('\n'))
writeFileSync(join(dir, 'host.tsv'), [
	'schema\tajo.hostimage.state/v1', 'result\tready', 'host_key_type\ted25519',
	'host_key_fingerprint\tSHA256:private-host-fingerprint', 'dmi_vendor\tPrivate vendor',
	'hostname\tprivate-host.example.test', 'authorized_key_count\t1', 'growth_occurred\tyes',
	'filesystem_size_bytes\t1048576', 'reason\t', '',
].join('\n'))
writeFileSync(join(dir, 'certs.tsv'), [
	'schema\tajo.certs.state/v1', 'generated\t1786200000', 'result\tready', 'reason\t',
	...['private-host.example.test', ...names.map(name => `${name}.private-host.example.test`)].map(name => `cert\t${name}\tok\tcurrent`), '',
].join('\n'))
for (const name of names) {
	mkdirSync(join(dir, name))
	writeFileSync(join(dir, name, 'ctr.log'), `${name} private log\n`)
}

process.env.DATABASE_PATH = ':memory:'
process.env.APP_URL = 'http://localhost:8080'
process.env.AJO_TICK_MS = '3600000'
process.env.AJO_OPS_FIFO = wire
process.env.AJO_APPS_FILE = join(dir, 'apps.tsv')
process.env.AJO_STATE_FILE = join(dir, 'host.tsv')
process.env.AJO_LOGS_DIR = dir
process.env.AJO_OPS_RESULT = join(dir, 'absent-ops.tsv')
process.env.AJO_DATA_FILE = join(dir, 'absent-data.tsv')
process.env.AJO_IMAGES_FILE = join(dir, 'absent-images.tsv')
process.env.AJO_PORTS_FILE = join(dir, 'absent-ports.tsv')
process.env.AJO_CERTS_FILE = join(dir, 'certs.tsv')
process.env.AJO_BACKUP_FILE = join(dir, 'absent-backup.tsv')
process.env.AJO_PREVIEWS_FILE = join(dir, 'absent-previews.tsv')
process.env.AJO_ALERTS_FILE = join(dir, 'alerts.json')
process.env.AJO_MAIL_FILE = join(dir, 'mail.json')

const database = await import('ajo-kit/database')
database.connect(':memory:')
const { db } = await import('../src/data')
await import('../src/wares')
const auth = await import('ajo-kit-auth')
const tokens = await import('../src/(app)/account/tokens/handler')
const scope = await import('../src/scope')
const host = await import('../src/(app)/handler')
const detail = await import('../src/(app)/apps/[name]/handler')
const { default: people } = await import('../src/(app)/people/wares')
const { default: config } = await import('../src/(app)/config/wares')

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

const browser = async (user: number, body: unknown = {}, authorization?: string) => {
	const plain = await auth.session.create(user)
	const res = response()
	auth.cookie.write(res, plain)
	const cookie = String(vi.mocked(res.setHeader).mock.calls[0]![1]).split(';')[0]!
	return authenticate(request('/account/tokens', { cookie, ...(authorization && { authorization }) }, body))
}

const bearer = (plain: string) => authenticate(request('/api/probe', { authorization: `Bearer ${plain}` }))
const create = async (user: number, body: unknown) => {
	const context = { emit: vi.fn() }
	const result = await tokens.actions.create(await browser(user, body), response(), context)
	return { ...result, context }
}
const count = async () => Number((await db().selectFrom('tokens').select(eb => eb.fn.countAll().as('total')).executeTakeFirstOrThrow()).total)

const denied = async (work: Promise<unknown>) => {
	const error = await work.then(() => null, error => error)
	expect(error).toMatchObject({ status: expect.any(Number) })
	expect([401, 403]).toContain(error.status)
}

let owner: number
let developer: number
let crew: number
let role: number
let operate: number
let deployer: number

beforeAll(async () => {
	await migrate(db())
	role = (await db().selectFrom('roles').select('id').where('name', '=', 'developer').executeTakeFirstOrThrow()).id
	operate = (await db().insertInto('roles').values({ id: 10001, name: 'operate-only', abilities: '["apps:operate"]' }).returning('id').executeTakeFirstOrThrow()).id
	deployer = (await db().insertInto('roles').values({ id: 10002, name: 'deploy-only', abilities: '["apps:deploy"]' }).returning('id').executeTakeFirstOrThrow()).id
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

test('management requires a session and refuses bearer escalation even beside a valid cookie', async () => {
	const existing = await create(owner, { name: 'Existing', app: 'demo' })
	const plain = await auth.token.create(owner, 'Broad existing token', ['*'])
	const identity = await browser(owner)
	delete identity.session
	const both = await bearer(plain)
	both.session = (await browser(owner)).session
	const callers = [
		request(), identity, await bearer(plain), both,
		await browser(owner, {}, `Bearer ${plain}`), await browser(owner, {}, 'Bearer invalid'),
	]
	const initial = await count()
	for (const req of callers) {
		const context = { emit: vi.fn() }
		await denied(tokens.page(req))
		await denied(tokens.actions.create({ ...req, body: { name: 'Escalated', app: 'blog' } }, response(), context))
		await denied(tokens.actions.revoke({ ...req, body: { id: auth.session.hash(existing.token) } }, response(), context))
		expect(context.emit).not.toHaveBeenCalled()
	}
	expect(await count()).toBe(initial)
	expect(await auth.token.validate(existing.token)).not.toBeNull()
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

test.each(['owner', 'developer'] as const)('a scoped %s sees only the App and its environments', async who => {
	const minted = await create(who === 'owner' ? owner : developer, { name: 'Demo CI', app: 'demo' })
	const req = await bearer(minted.token)
	expect(await scope.held(req)).toEqual(new Set(['demo']))
	for (const name of ['demo', 'staging.demo', 'abc123.demo']) {
		const view = await detail.page({ ...req, params: { name } })
		expect(view.name).toBe(name)
		expect(view.apps.kind).toBe('ok')
		if (view.apps.kind === 'ok') expect(view.apps.record.apps.map(app => app.name)).toEqual(['demo', 'staging.demo', 'abc123.demo'])
		expect(view.site).toBeUndefined()
		expect(view.certs.kind).toBe('ok')
		if (view.certs.kind === 'ok') expect(view.certs.record.certs.map(row => row.name)).toEqual([
			'demo.private-host.example.test', 'staging.demo.private-host.example.test', 'abc123.demo.private-host.example.test',
		])
	}
	for (const name of ['blog', 'staging.blog', 'demo-other', 'demo.example.test']) {
		await expect(detail.page({ ...req, params: { name } })).rejects.toMatchObject({ status: 404 })
	}
})

test('cookie visibility keeps the existing global and team behavior', async () => {
	expect(await scope.held(await browser(owner))).toBeUndefined()
	expect(await scope.held(await browser(developer))).toEqual(new Set(['blog', 'demo']))
})

test('scoped tokens cannot read the global Host payload or exercise host and lifecycle powers', async () => {
	const ownerPage = await host.page(await browser(owner))
	expect(ownerPage.host.kind).toBe('ok')
	expect(ownerPage.self.name).toBeTruthy()
	const plain = await auth.token.create(owner, 'Scoped wildcard', ['*'], { subject: 'app:demo' })
	const req = await bearer(plain)
	await expect(host.page(req)).rejects.toMatchObject({ status: 403 })
	await expect(host.head(req)).rejects.toMatchObject({ status: 403 })
	await expect(host.actions.operate({ ...req, body: { verb: 'update', app: 'host' } })).rejects.toMatchObject({ status: 403 })
	for (const middleware of [...people, ...config]) {
		expect(() => middleware(req, response(), vi.fn())).toThrow()
	}
	const deployed = await create(owner, { name: 'Deploy only', app: 'demo' })
	const deployReq = await bearer(deployed.token)
	await expect(host.actions.operate({ ...deployReq, body: { verb: 'restart', app: 'demo' } })).rejects.toMatchObject({ status: 403 })
	expect(readFileSync(wire, 'utf8')).toBe('')
})

test.each(['membership', 'claim', 'role', 'grant', 'team'] as const)('the next request loses bearer visibility after %s removal', async removal => {
	const minted = await create(developer, { name: 'Losing authority', app: 'demo' })
	expect(await scope.held(await bearer(minted.token))).toEqual(new Set(['demo']))
	if (removal === 'membership') await auth.team.leave(crew, developer)
	if (removal === 'claim') await auth.team.release(crew, 'app:demo')
	if (removal === 'role') await auth.team.join(crew, developer, operate)
	if (removal === 'grant') await db().updateTable('roles').set({ abilities: '["apps:operate"]' }).where('id', '=', role).execute()
	if (removal === 'team') await auth.team.remove(crew)
	const req = await bearer(minted.token)
	expect(req.user?.id).toBe(developer)
	expect(await scope.held(req)).toEqual(new Set())
	await expect(detail.page({ ...req, params: { name: 'demo' } })).rejects.toMatchObject({ status: 404 })
	await expect(auth.admit(req, 'app:demo', 'apps:deploy')).rejects.toMatchObject({ status: 403 })
})

test('global grant removal is reflected in the next scoped Owner request', async () => {
	const minted = await create(owner, { name: 'Owner CI', app: 'demo' })
	await db().updateTable('roles').set({ abilities: '[]' }).where('name', '=', 'owner').execute()
	expect(await scope.held(await bearer(minted.token))).toEqual(new Set())
})

test.each(['app:staging.demo', 'app:', 'app:Demo', 'app:demo ', ' app:demo', 'app:demo/other', 'other:demo'])('a noncanonical stored subject %j grants no visibility', async subject => {
	const plain = await auth.token.create(owner, 'Malformed subject', ['*'], { subject })
	expect(await scope.held(await bearer(plain))).toEqual(new Set())
})

test('missing subject and unrelated token abilities fail closed', async () => {
	for (const abilities of [[], ['people:manage']]) {
		const plain = await auth.token.create(owner, 'No App ability', abilities, { subject: 'app:demo' })
		expect(await scope.held(await bearer(plain))).toEqual(new Set())
	}
	const plain = await auth.token.create(owner, 'Missing subject', ['apps:deploy'], { subject: 'app:demo' })
	const req = await bearer(plain)
	delete (req.token as Partial<NonNullable<Request['token']>>).subject
	expect(await scope.held(req)).toEqual(new Set())
})

test('global bearer visibility intersects the same permission and current team grants', async () => {
	const broad = await auth.token.create(owner, 'Global deploy', ['apps:deploy'])
	expect(await scope.held(await bearer(broad))).toBeUndefined()
	await db().deleteFrom('members').where('user', '=', owner).execute()
	await db().insertInto('members').values({ user: owner, role: operate }).execute()
	expect(await scope.held(await bearer(broad))).toEqual(new Set())
	await db().insertInto('members').values({ user: developer, role: deployer }).execute()
	const teams = await auth.token.create(developer, 'Current teams', ['apps:deploy'])
	await db().deleteFrom('members').where('user', '=', developer).execute()
	expect(await scope.held(await bearer(teams))).toEqual(new Set(['blog', 'demo']))
	await auth.team.release(crew, 'app:blog')
	expect(await scope.held(await bearer(teams))).toEqual(new Set(['demo']))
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
