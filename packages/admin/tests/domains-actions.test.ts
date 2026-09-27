import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import type { Request } from 'ajo-kit'
import { afterAll, beforeAll, beforeEach, expect, test, vi } from 'vitest'
import { res, session, setup } from './helpers'

const fixture = vi.hoisted(() => ({ wire: '' }))
vi.mock('ajo-admin-host', async importOriginal => {
	const host = await importOriginal<typeof import('ajo-admin-host')>()
	return { ...host, readText: vi.fn(host.readText), writePipe: vi.fn(host.writePipe), stat: vi.fn((path: string) => {
		const value = host.stat(path)
		return path === fixture.wire ? { ...value, type: 'fifo' as const } : value
	}) }
})
const dir = mkdtempSync(join(tmpdir(), 'admin-domains-'))
const at = (path: string) => { mkdirSync(dirname(join(dir, path)), { recursive: true }); return join(dir, path) }
fixture.wire = at('ops/requests')
mkdirSync(at('ops/results'))
writeFileSync(fixture.wire, '')
writeFileSync(at('state/host.tsv'), ['schema\tajo.hostimage.state/v2', 'result\tready', 'host_key_type\ted25519', 'host_key_fingerprint\tSHA256:test', 'hostname\tcanary.example.test', 'authorized_key_count\t1', 'growth_occurred\tno', 'filesystem_size_bytes\t1048576', 'reason\t'].join('\n'))
writeFileSync(at('state/apps/apps.tsv'), ['schema\tajo.apps.state/v2', 'generated\t1800000000', 'result\tready', 'reason\t', ...['blog', 'staging.blog', 'abc.blog', 'admin', 'shop'].map(name => `app\t${name}\tlocalhost/${name}:v1\trunning\t2026-09-15\tUp\t51200\t900`)].join('\n'))
writeFileSync(at('state/domains/domains.tsv'), ['schema\tajo.domains.state/v1', 'generated\t1800000000', 'result\tready', 'reason\t', 'domain\tblog\tblog.test\tfalse\ttxt_required'].join('\n'))
writeFileSync(at('state/certs/certs.tsv'), ['schema\tajo.certs.state/v1', 'generated\t1800000000', 'result\tready', 'reason\t', ...['blog.test', 'shop.test', 'canary.example.test'].map(name => `cert\t${name}\tok\tcurrent`)].join('\n'))
process.env.APP_URL = 'http://localhost:8080'
process.env.AJO_TICK_MS = '3600000'
process.env.AJO_ROOT = dir
const db = await setup()
const operations = await import('../src/domain-ops')
const auth = await import('ajo-kit-auth')
const handler = await import('../src/(app)/apps/[name]/settings/domains/handler')
const host = await import('ajo-admin-host')
const browser = (user: number, body: unknown = {}) => session(user, { path: '/apps/blog/settings/domains', originalUrl: '/apps/blog/settings/domains', method: 'POST', headers: { host: 'localhost:8080' }, body, query: {}, params: { name: 'blog' }, track: vi.fn() } as unknown as Request)
let owner: number
let developer: number
beforeAll(async () => {
	owner = (await db().insertInto('users').values({ email: 'owner@domains.test', name: 'Owner', password: null }).returning('id').executeTakeFirstOrThrow()).id
	developer = (await db().insertInto('users').values({ email: 'dev@domains.test', name: 'Dev', password: null }).returning('id').executeTakeFirstOrThrow()).id
	const role = await db().selectFrom('roles').select('id').where('name', '=', 'owner').executeTakeFirstOrThrow()
	await db().insertInto('members').values({ user: owner, role: role.id }).execute()
})
beforeEach(() => { writeFileSync(fixture.wire, ''); vi.clearAllMocks() })
afterAll(() => rmSync(dir, { recursive: true, force: true }))

test('owner loader tracks host and joins only exact registered certificate names', async () => {
	const req = await browser(owner)
	const data = await handler.page(req)
	expect(data.target).toBe('blog')
	expect(data.defaultUrl).toBe('https://blog.canary.example.test')
	expect(data.defaultServing).toBe(false)
	expect(data.certs.map(row => row.name)).toEqual(['blog.test'])
	expect(data.domains.kind === 'ok' && data.domains.record.rows.map(row => row.app)).toEqual(['blog'])
	expect(data.operable).toBe(true)
	expect(req.track).toHaveBeenCalledWith('host')
	expect(JSON.stringify(data)).not.toContain('challenge')
	expect(JSON.stringify(data)).not.toContain('APP_URL')
})

// One ware guards the whole settings branch through the real kit router: the
// Domains and Secrets pages, their layout and their actions.
test('the settings ware refuses developers and non-production names before host I/O', async () => {
	const { create: server } = await import('ajo-kit/server')
	const blank = async () => ({ default: () => null })
	const settings = '/src/(app)/apps/[name]/settings'
	const handle = await server(() => '', {
		routes: { [`${settings}/layout.tsx`]: blank, [`${settings}/domains/page.tsx`]: blank, [`${settings}/secrets/page.tsx`]: blank },
		handlers: {
			[`${settings}/handler.ts`]: () => import('../src/(app)/apps/[name]/settings/handler'),
			[`${settings}/domains/handler.ts`]: () => import('../src/(app)/apps/[name]/settings/domains/handler'),
			[`${settings}/secrets/handler.ts`]: () => import('../src/(app)/apps/[name]/settings/secrets/handler'),
		},
		wares: {
			'/src/wares.ts': () => import('../src/wares'),
			'/src/(app)/wares.ts': () => import('../src/(app)/wares'),
			[`${settings}/wares.ts`]: () => import('../src/(app)/apps/[name]/settings/wares'),
		},
	})
	const cookie = async (user: number) => (await browser(user)).headers.cookie as string
	const fetch = async (method: string, target: string, user: number, body?: unknown) => {
		const [path, query] = target.split('?')
		const response = await handle({
			method, target, path, originalUrl: target, params: {}, query: query ? { [query]: '' } : {}, body,
			headers: { accept: 'application/json', host: 'localhost:8080', origin: 'http://localhost:8080', cookie: await cookie(user) },
			read: async () => new Uint8Array(),
		} as unknown as Request)
		return { status: response.statusCode, cache: response.getHeader('cache-control'), body: JSON.parse(String(response.body)) }
	}
	const requests = (app: string) => [
		['GET', `/apps/${app}/settings/domains`, undefined],
		['GET', `/apps/${app}/settings/secrets`, undefined],
		['POST', `/apps/${app}/settings/domains?/request`, { operation: 'add', domain: 'blog.test' }],
		['POST', `/apps/${app}/settings/secrets?/save`, { id: 'a'.repeat(32), revision: 'b'.repeat(32), set: [], remove: [] }],
	] as const
	for (const [user, app, status] of [[developer, 'blog', 403], [owner, 'admin', 404], [owner, 'staging.blog', 404]] as const) {
		for (const [method, target, body] of requests(app)) {
			vi.clearAllMocks()
			expect((await fetch(method, target, user, body)).status, `${method} ${target}`).toBe(status)
			expect(host.readText).not.toHaveBeenCalled()
			expect(host.stat).not.toHaveBeenCalled()
			expect(host.writePipe).not.toHaveBeenCalled()
		}
	}
	// Secret names and receipts are never cached: the kit sends no-store on every page response.
	const served = await fetch('GET', '/apps/blog/settings/domains', owner)
	expect(served.status).toBe(200)
	expect(served.cache).toBe('no-store')
	expect(served.body.data.map((entry: { name?: string; target?: string }) => entry.name ?? entry.target)).toEqual(['blog', 'blog'])
})

test('cookie mutation requires real CSRF proof before the domain action', async () => {
	const req = await browser(owner, { operation: 'add', app: 'blog', domain: 'blog.test' })
	for (const headers of [req.headers, { ...req.headers, origin: 'https://foreign.test' }]) {
		expect(() => auth.wares.csrf({ ...req, headers }, res(), vi.fn())).toThrow()
	}
	expect(host.writePipe).not.toHaveBeenCalled()
	req.headers.origin = 'http://localhost:8080'
	const next = vi.fn()
	auth.wares.csrf(req, res(), next)
	expect(next).toHaveBeenCalledOnce()
	await handler.actions.request(req)
	expect(host.writePipe).toHaveBeenCalledOnce()
})

test('submission writes one bounded tuple and redirects without claiming completion or exposing TXT', async () => {
	const result = await handler.actions.request(await browser(owner, { operation: 'add', app: 'blog', domain: 'blog.test', challenge: 'ignored' }))
	const query = new URL(result.redirect, 'http://localhost:8080').searchParams
	const id = query.get('id')!
	expect(id).toMatch(/^[a-f0-9]{32}$/)
	expect(readFileSync(fixture.wire, 'utf8')).toBe(`ajo.domain.request/v1\t${id}\tadd\tblog\tblog.test\n`)
	expect([...query.keys()].sort()).toEqual(['app', 'domain', 'id', 'operation'])
	expect(result.redirect).toMatch(/^\/apps\/blog\/settings\/domains\?/)
	expect(result).not.toHaveProperty('topics')
	const req = await browser(owner); req.query = Object.fromEntries(query)
	const waiting = await handler.page(req)
	expect(waiting.receipt).toEqual({ kind: 'missing' })
	const now = Math.floor(Date.now() / 1000)
	const receipt = { schema: 'ajo.receipt/v1', id, kind: 'domain', target: 'blog', state: 'pending', detail: 'txt_required', generated: now, operation: 'add', domain: 'blog.test', challenge: 'b'.repeat(64), expires: now + 3600 }
	const path = join(dir, 'ops', 'results', `domain.${id}.json`)
	writeFileSync(path, JSON.stringify(receipt))
	expect((await handler.page(req)).receipt).toEqual({ kind: 'ok', record: receipt })
	// The receipt is bound to the whole request: another App is refused before
	// the read, another domain or operation reads as invalid.
	for (const key of ['app', 'domain', 'operation']) {
		const value = key === 'app' ? 'shop' : key === 'domain' ? 'other.test' : 'check'
		if (key === 'app') await expect(handler.page({ ...req, query: { ...req.query, [key]: value } })).rejects.toMatchObject({ status: 400 })
		else expect((await handler.page({ ...req, query: { ...req.query, [key]: value } })).receipt).toEqual({ kind: 'invalid' })
	}
	for (const bad of [{ ...receipt, target: 'shop' }, { ...receipt, kind: 'ops' }, { ...receipt, challenge: undefined }, { ...receipt, state: 'running' }]) {
		writeFileSync(path, JSON.stringify(bad))
		expect((await handler.page(req)).receipt).toEqual({ kind: 'invalid' })
	}
	const settled = { schema: 'ajo.receipt/v1', id, kind: 'domain', target: 'blog', state: 'succeeded', detail: 'already_registered', generated: now, operation: 'add', domain: 'blog.test' }
	writeFileSync(path, JSON.stringify(settled))
	expect((await handler.page(req)).receipt).toEqual({ kind: 'ok', record: settled })
})


test.each([
	[Object.assign(new Error('cannot resolve filesystem path within declared roots: No such file or directory'), { name: 'InternalError' }), { kind: 'missing' }],
	[new ReferenceError('filesystem path is outside declared roots'), { kind: 'invalid' }],
	[Object.assign(new Error('filesystem read failed: I/O error'), { name: 'InternalError' }), { kind: 'invalid' }],
] as const)('classifies native receipt stat failure without hiding policy or I/O errors', (failure, expected) => {
	vi.mocked(host.stat).mockImplementationOnce(() => { throw failure })
	expect(operations.domainReceipt({
		id: 'a'.repeat(32),
		operation: 'add',
		app: 'blog',
		domain: 'blog.test',
	})).toEqual(expected)
})

test('receipt paths and result sizes are bounded without listing private results', async () => {
	const req = await browser(owner)
	for (const id of ['../outside', 'a/b', ['abc', 'def'], 'a'.repeat(65)]) {
		vi.clearAllMocks()
		await expect(handler.page({ ...req, query: { id, app: 'blog', domain: 'blog.test', operation: 'add' } })).rejects.toMatchObject({ status: 400 })
		expect(host.readText).not.toHaveBeenCalled()
	}
	writeFileSync(join(dir, 'ops', 'results', 'domain.oversized.json'), 'x'.repeat(4097))
	const invalid = await handler.page({ ...req, query: { id: 'oversized', app: 'blog', domain: 'blog.test', operation: 'add' } })
	expect(invalid.receipt).toEqual({ kind: 'invalid' })
})

test('actions reject reserved namespaces, environments, injection, and unconfirmed retirement', async () => {
	for (const body of [
		{ operation: 'add', app: 'blog', domain: 'canary.example.test' },
		{ operation: 'add', app: 'blog', domain: 'another.canary.example.test' },
		{ operation: 'add', app: 'staging.blog', domain: 'blog.test' },
		{ operation: 'add', app: 'admin', domain: 'blog.test' },
		{ operation: 'add', app: 'blog', domain: 'blog.test\nother' },
		{ operation: ['add'], app: 'blog', domain: 'blog.test' },
		{ operation: 'remove', app: 'blog', domain: 'blog.test', confirm: 'other.test' },
	]) await expect(handler.actions.request(await browser(owner, body))).rejects.toMatchObject({ status: 400 })
	await expect(handler.actions.request(await browser(owner, { operation: 'add', app: 'shop', domain: 'shop.test' }))).rejects.toMatchObject({ status: 400 })
	expect(host.writePipe).not.toHaveBeenCalled()
	await handler.actions.request(await browser(owner, { operation: 'remove', app: 'blog', domain: 'blog.test', confirm: 'blog.test' }))
	expect(readFileSync(fixture.wire, 'utf8')).toMatch(/\tremove\tblog\tblog.test\n$/)
})


test('the automatic address keeps its link during a failed renewal with existing material', async () => {
	const file = join(dir, 'state', 'certs', 'certs.tsv')
	const original = readFileSync(file, 'utf8')
	try {
		for (const detail of ['acme_status_1', 'no_material']) {
			writeFileSync(file, ['schema\tajo.certs.state/v1', 'generated\t1800000000', 'result\tready', 'reason\t',
				`cert\tblog.canary.example.test\tfailed\t${detail}`].join('\n'))
			const data = await handler.page(await browser(owner))
			expect(data.defaultServing).toBe(detail !== 'no_material')
		}
	} finally { writeFileSync(file, original) }
})
