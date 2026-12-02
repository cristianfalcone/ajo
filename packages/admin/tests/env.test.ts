import { mkdtempSync, mkdirSync, readFileSync, renameSync, rmSync, statSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { afterAll, beforeEach, expect, test, vi } from 'vitest'
import type { RequestData } from '../src/env'

const fixture = vi.hoisted(() => ({ fifo: '' }))
vi.mock('ajo-admin-host', async original => {
	const host = await original<typeof import('ajo-admin-host')>()
	return {
		...host,
		writePipe: vi.fn((path: string, text: string) => writeFileSync(path, text)),
		stat: vi.fn((path: string) => {
			const info = host.stat(path)
			return path === fixture.fifo ? { ...info, type: 'fifo' as const } : info
		}),
	}
})
vi.mock('ajo-kit/server', () => ({ emit: vi.fn() }))

const base = mkdtempSync(join(tmpdir(), 'admin-env-'))
const root = join(base, 'ops', 'config')
const results = join(base, 'ops', 'results')
for (const name of ['requests', 'views']) mkdirSync(join(root, name), { recursive: true })
mkdirSync(results)
fixture.fifo = join(base, 'ops', 'requests')
writeFileSync(fixture.fifo, '')
process.env.AJO_ROOT = base

const config = await import('../src/env')
const host = await import('ajo-admin-host')
const { emit } = await import('ajo-kit/server')
const now = 1800000000
const request = (overrides: Partial<RequestData> = {}): RequestData => ({
	actor: '7', deadline: now + 120, id: 'a'.repeat(32), remove: ['OLD'], revision: 'b'.repeat(32), schema: 'ajo.env.request/v1',
	set: [{ name: 'NEW', value: ' literal\t$="# ' }], target: 'blog', ...overrides,
})

afterAll(() => rmSync(base, { recursive: true, force: true }))
beforeEach(() => {
	rmSync(join(root, 'requests'), { recursive: true, force: true })
	mkdirSync(join(root, 'requests'))
	writeFileSync(fixture.fifo, '')
	vi.clearAllMocks()
})

test('reads the value-free view app-env projects, protected names and jq layout included', () => {
	const view = { schema: 'ajo.env.view/v1', target: 'demo', revision: 'c'.repeat(32), present: true, names: ['APP_URL', 'NODE_ENV', 'API_KEY'], applied: false, generated: now }
	writeFileSync(join(root, 'views', 'demo.json'), `${JSON.stringify(view, null, 2)}\n`)
	expect(config.view('demo')).toEqual({ kind: 'ok', record: view })
	for (const bad of [{ ...view, target: 'shop' }, { ...view, names: 'API_KEY' }, { ...view, revision: 'short' }]) {
		writeFileSync(join(root, 'views', 'demo.json'), JSON.stringify(bad))
		expect(config.view('demo')).toEqual({ kind: 'invalid' })
	}
})

test('reads the attempt receipt bound to its id, target and a known state', () => {
	const id = 'a'.repeat(32)
	const receipt = { schema: 'ajo.receipt/v1', id, kind: 'config', target: 'blog', state: 'running', detail: 'accepted', generated: now }
	const path = join(results, `config.${id}.json`)
	writeFileSync(path, JSON.stringify(receipt))
	expect(config.result(id, 'blog')).toEqual({ kind: 'ok', record: receipt })
	expect(config.result(id, 'shop')).toEqual({ kind: 'invalid' })
	for (const bad of [{ ...receipt, id: 'c'.repeat(32) }, { ...receipt, kind: 'deploy' }, { ...receipt, state: 'pending' }, { ...receipt, generated: 0 }]) {
		writeFileSync(path, JSON.stringify(bad))
		expect(config.result(id, 'blog')).toEqual({ kind: 'invalid' })
	}
	rmSync(path)
	expect(config.result(id, 'blog')).toEqual({ kind: 'missing' })
})

test('request bytes equal jq ASCII compact encoding and preserve literal bytes semantically', () => {
	const value = request({ set: [{ name: 'UNICODE', value: 'café 😀' }, { name: 'LITERAL', value: ' \t$="# ' }], remove: [] })
	config.dispatch(value)
	const written = readFileSync(join(root, 'requests', `${value.id}.json`))
	const jq = Buffer.from('{"actor":"7","deadline":1800000120,"id":"' + 'a'.repeat(32) + '","remove":[],"revision":"' + 'b'.repeat(32) + '","schema":"ajo.env.request/v1","set":[{"name":"UNICODE","value":"caf\\u00e9 \\ud83d\\ude00"},{"name":"LITERAL","value":" \\t$=\\"# "}],"target":"blog"}\n')
	expect(written).toEqual(jq)
	expect(JSON.parse(written.toString())).toEqual(value)
})

test.each(['APP_URL', 'NODE_ENV', 'HOST', 'PORT', 'TRUST_PROXY', 'DATABASE_PATH', 'AJO_TOKEN'])('refuses protected name %s in set and remove before the spool', name => {
	expect(() => config.dispatch(request({ set: [{ name, value: 'x'.repeat(32) }], remove: [] }))).toThrow(TypeError)
	expect(() => config.dispatch(request({ set: [], remove: [name] }))).toThrow(TypeError)
	expect(() => config.dispatch(request({ id: '../escape' }))).toThrow(TypeError)
	expect(host.writePipe).not.toHaveBeenCalled()
})

test('bounds the request file at 64 KiB and leaves value rules to the host', () => {
	expect(() => config.dispatch(request({ set: [{ name: 'X', value: 'x'.repeat(66000) }], remove: [] }))).toThrow(RangeError)
	config.dispatch(request({ set: [{ name: 'APP_SECRET', value: 'short' }], remove: [] }))
	expect(readFileSync(fixture.fifo, 'utf8')).toBe(`ajo.env.request/v1\t${'a'.repeat(32)}\tblog\n`)
})

test('creates one exclusive 0600 request and sends only schema id target', () => {
	const value = request()
	config.dispatch(value)
	const path = join(root, 'requests', `${value.id}.json`)
	expect(statSync(path).mode & 0o777).toBe(0o600)
	expect(JSON.parse(readFileSync(path, 'utf8'))).toEqual(value)
	expect(readFileSync(fixture.fifo, 'utf8')).toBe(`ajo.env.request/v1\t${value.id}\tblog\n`)
	expect(() => config.dispatch(value)).toThrow()
	expect(readFileSync(path, 'utf8')).toContain('literal')
})

test.each([Object.assign(new Error('missing'), { code: 'ENOENT' }), Object.assign(new Error('filesystem: No such file or directory'), { name: 'InternalError' })])('classifies native absence distinctly', error => {
	vi.mocked(host.stat).mockImplementationOnce(() => { throw error })
	expect(config.result('a'.repeat(32), 'blog')).toEqual({ kind: 'missing' })
})

test.each([new ReferenceError('outside root'), Object.assign(new Error('I/O error'), { name: 'InternalError' })])('does not hide policy or I/O errors as missing', error => {
	vi.mocked(host.stat).mockImplementationOnce(() => { throw error })
	expect(config.result('a'.repeat(32), 'blog')).toEqual({ kind: 'invalid' })
})

test('view publication emits the exact active target topic without polling', async () => {
	config.observe('blog')
	const before = vi.mocked(emit).mock.calls.length
	writeFileSync(join(root, 'views', '.publish'), '{}')
	renameSync(join(root, 'views', '.publish'), join(root, 'views', 'blog.json'))
	await expect.poll(() => vi.mocked(emit).mock.calls.length, { timeout: 3000 }).toBeGreaterThan(before)
	expect(emit).toHaveBeenCalledWith('app-config:blog')
})

test('a dev reload moves the watch onto the new graph instead of emitting into the stale one', async () => {
	const stale = vi.mocked(emit)
	vi.resetModules()
	vi.doMock('ajo-kit/server', () => ({ emit: vi.fn() }))
	const reloaded = await import('../src/env')
	const fresh = vi.mocked((await import('ajo-kit/server')).emit)
	expect(fresh).not.toBe(stale)
	reloaded.observe('shop')
	stale.mockClear()
	writeFileSync(join(root, 'views', '.publish'), '{}')
	renameSync(join(root, 'views', '.publish'), join(root, 'views', 'shop.json'))
	await expect.poll(() => fresh.mock.calls.length, { timeout: 3000 }).toBeGreaterThan(0)
	expect(fresh).toHaveBeenCalledWith('app-config:shop')
	await new Promise(resolve => setTimeout(resolve, 100))
	expect(stale).not.toHaveBeenCalled()
})
