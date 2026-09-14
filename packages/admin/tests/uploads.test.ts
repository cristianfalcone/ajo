import { mkdtempSync, readFileSync, readdirSync, rmSync, statSync, unlinkSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { createHash } from 'node:crypto'
import type { Request } from 'ajo-kit'
import { afterEach, beforeEach, expect, test, vi } from 'vitest'
import { migrate } from './database'
import * as migration from '../db/migrations/0005_uploads'

vi.mock('ajo-admin-host', async importOriginal => {
	const actual = await importOriginal<typeof import('ajo-admin-host')>()
	return { ...actual, writeBytesCreate: vi.fn(actual.writeBytesCreate), removeFile: vi.fn(actual.removeFile), statfs: vi.fn(actual.statfs), sha256Files: vi.fn(actual.sha256Files) }
})

let root: string
let database: typeof import('ajo-kit/database')
let auth: typeof import('ajo-kit-auth')
let uploads: typeof import('../src/uploads')
let host: typeof import('ajo-admin-host')
let actual: typeof import('ajo-admin-host')
let handle: Awaited<ReturnType<typeof import('ajo-kit/server')['create']>>
let db: ReturnType<typeof import('../src/data')['db']>
const hash = (bytes: Uint8Array) => createHash('sha256').update(bytes).digest('hex')
const stored = () => db.selectFrom('uploads').selectAll().execute()
const names = () => readdirSync(join(root, 'uploads'))
const path = (id: string, index = 0) => join(root, 'uploads', `${id}-${index}`)
const bytes = (size: number, fill = 47) => new Uint8Array(size).fill(fill)

async function boot(fresh: boolean) {
	if (!fresh) await database.close()
	vi.resetModules()
	database = await import('ajo-kit/database')
	database.connect(join(root, 'database.sqlite'))
	const data = await import('../src/data')
	db = data.db()
	if (fresh) await migrate(db)
	auth = await import('ajo-kit-auth')
	auth.configure(() => db)
	host = await import('ajo-admin-host')
	actual = await vi.importActual<typeof import('ajo-admin-host')>('ajo-admin-host')
	vi.mocked(host.writeBytesCreate).mockReset().mockImplementation(actual.writeBytesCreate)
	vi.mocked(host.removeFile).mockReset().mockImplementation(actual.removeFile)
	vi.mocked(host.statfs).mockReset().mockImplementation(actual.statfs)
	vi.mocked(host.sha256Files).mockReset().mockImplementation(actual.sha256Files)
	uploads = await import('../src/uploads')
	const { create } = await import('ajo-kit/server')
	handle = await create(() => '', {
		routes: {},
		handlers: {
			'/src/(app)/uploads/handler.ts': () => import('../src/(app)/uploads/handler'),
			'/src/(app)/uploads/[id]/handler.ts': () => import('../src/(app)/uploads/[id]/handler'),
		},
		wares: {
			'/src/wares.ts': async () => ({ default: [auth.wares.session(), auth.wares.csrf] }),
			'/src/(app)/wares.ts': async () => ({ default: [auth.auth()] }),
		},
	})
}

beforeEach(async () => {
	root = mkdtempSync(join(tmpdir(), 'admin-uploads-'))
	process.env.AJO_DATA = root
	process.env.APP_URL = 'http://localhost:8080'
	await boot(true)
	vi.spyOn(console, 'error').mockImplementation(() => {})
})

afterEach(async () => {
	await database.close()
	rmSync(root, { recursive: true, force: true })
})

async function principal(owner = false) {
	const user = (await db.insertInto('users').values({ email: `${Math.random()}@uploads.test`, name: 'Uploader', password: null, verified: null }).returning('id').executeTakeFirstOrThrow()).id
	const role = (await db.selectFrom('roles').select('id').where('name', '=', owner ? 'owner' : 'developer').executeTakeFirstOrThrow()).id
	if (owner) await db.insertInto('members').values({ user, role }).execute()
	const team = await auth.team.create(`team-${user}`)
	await auth.team.join(team, user, role)
	await auth.team.claim(team, 'app:demo')
	await auth.team.claim(team, 'app:blog')
	const token = await auth.token.create(user, 'Upload', ['apps:deploy'], { subject: 'app:demo' })
	return { user, role, team, token }
}

type Input = { headers?: Request['headers']; read?: Request['read'] }
const invoke = async (method: string, target: string, token?: string, body?: unknown, options: Input = {}) => {
	const raw = body instanceof Uint8Array ? body : body === undefined ? new Uint8Array() : new TextEncoder().encode(JSON.stringify(body))
	const headers = {
		...(token && { authorization: `Bearer ${token}` }),
		...(body !== undefined && { 'content-type': body instanceof Uint8Array ? 'application/octet-stream' : 'application/json', 'content-length': String(raw.byteLength) }),
		...options.headers,
	}
	const read = options.read ?? (async (limit: number) => {
		if (raw.byteLength > limit) throw Object.assign(new Error('Body exceeds limit'), { status: 413 })
		return raw
	})
	const response = await handle({ method, target, path: target, originalUrl: target, headers, params: {}, query: {}, read })
	const text = typeof response.body === 'string' ? response.body : ''
	return { status: response.statusCode, body: text ? JSON.parse(text) : null, headers: response.headers }
}
const start = (token: string, value: Uint8Array, target = 'demo') => invoke('POST', '/api/uploads', token, { target, size: value.length, sha256: hash(value) })
const part = (token: string, id: string, value: Uint8Array, offset = 0, options: Input = {}) => invoke('PUT', `/api/uploads/${id}`, token, value, { ...options, headers: { 'upload-offset': String(offset), ...options.headers } })
const complete = (token: string, id: string) => invoke('POST', `/api/uploads/${id}`, token)
const inspect = (token: string, id: string) => invoke('GET', `/api/uploads/${id}`, token)
const cancel = (token: string, id: string) => invoke('DELETE', `/api/uploads/${id}`, token)
const deferred = <T>() => {
	let resolve!: (value: T) => void
	const promise = new Promise<T>(done => { resolve = done })
	return { promise, resolve }
}

test('real API routing receives binary chunks, exact retries and an idempotent stored-only receipt', async () => {
	const { token } = await principal()
	const value = bytes(uploads.limits.chunk + 17)
	value[value.length - 1] = 0
	const created = await start(token, value, 'staging.demo')
	expect(created.status).toBe(201)
	expect(created.body).toMatchObject({ id: expect.stringMatching(/^[a-f0-9]{32}$/), target: 'staging.demo', state: 'receiving', offset: 0, size: value.length, sha256: hash(value) })
	expect(created.body.expiry - created.body.created).toBe(15 * 60 * 1000)
	expect(created.body).not.toHaveProperty('user')
	expect(created.body).not.toHaveProperty('token')
	expect(JSON.stringify(created.body)).not.toContain(root)
	expect(created.headers.get('cache-control')).toBe('no-store')
	const id = created.body.id
	const first = value.slice(0, uploads.limits.chunk)
	expect((await part(token, id, first)).body.offset).toBe(uploads.limits.chunk)
	const writes = vi.mocked(host.writeBytesCreate).mock.calls.length
	expect((await part(token, id, first)).body.offset).toBe(uploads.limits.chunk)
	expect(vi.mocked(host.writeBytesCreate).mock.calls).toHaveLength(writes)
	expect((await part(token, id, value.slice(uploads.limits.chunk), uploads.limits.chunk)).body.offset).toBe(value.length)
	expect((await complete(token, id)).body.state).toBe('ready')
	const hashes = vi.mocked(host.sha256Files).mock.calls.length
	expect((await complete(token, id)).body.state).toBe('ready')
	expect(vi.mocked(host.sha256Files).mock.calls).toHaveLength(hashes)
	expect((await inspect(token, id)).body.state).toBe('ready')
	expect(statSync(join(root, 'uploads')).mode & 0o777).toBe(0o700)
	expect(statSync(path(id)).mode & 0o777).toBe(0o600)
	expect(Buffer.concat([readFileSync(path(id)), readFileSync(path(id, 1))])).toEqual(Buffer.from(value))
	expect((await cancel(token, id)).status).toBe(204)
	expect(await stored()).toEqual([])
	expect(names()).toEqual([])
})

test('scope, account and originating credential are required even for Owner', async () => {
	const owner = await principal(true)
	const other = await principal()
	const value = bytes(8)
	const { body: { id } } = await start(owner.token, value)
	const sibling = await auth.token.create(owner.user, 'Sibling', ['apps:deploy'], { subject: 'app:demo' })
	const blog = await auth.token.create(owner.user, 'Blog', ['apps:deploy'], { subject: 'app:blog' })
	const global = await auth.token.create(owner.user, 'Global', ['*'])
	for (const token of [other.token, sibling, blog]) {
		expect((await inspect(token, id)).status).toBe(404)
		expect((await cancel(token, id)).status).toBe(404)
	}
	expect((await start(owner.token, value, 'blog')).status).toBe(403)
	expect((await start(global, value)).status).toBe(403)
	const read = vi.fn(async () => value)
	expect((await part(global, id, value, 0, { read })).status).toBe(403)
	expect(read).not.toHaveBeenCalled()
	expect((await invoke('GET', `/api/uploads/${id}`)).status).toBe(401)
	const cookie = await auth.session.create(owner.user)
	let header = ''
	auth.cookie.write({ setHeader: (_: string, value: unknown) => { header = String(value).split(';')[0] } } as never, cookie)
	expect((await invoke('GET', `/api/uploads/${id}`, undefined, undefined, { headers: { cookie: header } })).status).toBe(403)
	expect((await invoke('GET', `/api/uploads/${id}`, 'invalid', undefined, { headers: { cookie: header } })).status).toBe(401)
	expect((await stored())[0].offset).toBe(0)
})

test.each(['app:staging.demo', 'app:demo.other', 'app:', 'app:Demo', 'app:demo/..'])('malformed stored scope %s never broadens Owner authority', async subject => {
	const { token } = await principal(true)
	await db.updateTable('tokens').set({ subject }).where('id', '=', auth.session.hash(token)).execute()
	expect((await start(token, bytes(1))).status).toBe(403)
	expect(await stored()).toEqual([])
})

test('operate-only credentials cannot reserve upload storage', async () => {
	const { user } = await principal(true)
	const token = await auth.token.create(user, 'Operations', ['apps:operate'], { subject: 'app:demo' })
	expect((await start(token, bytes(1))).status).toBe(403)
	expect(await stored()).toEqual([])
})

test.each(['../demo', 'demo/', 'a.b.demo', 'DEMO', '-demo', 'demo-', 'a'.repeat(33), `env.${'a'.repeat(33)}`, 'demo\\other'])('invalid target %s cannot select a path', async target => {
	const { token } = await principal()
	expect((await start(token, bytes(1), target)).status).toBe(400)
	expect(await stored()).toEqual([])
})

test('metadata validates size/digest and rejects authority or filename overrides', async () => {
	const { token } = await principal()
	for (const changes of [{ size: 0 }, { size: -1 }, { size: 0.5 }, { size: '1' }, { sha256: 'F'.repeat(64) }, { sha256: '0'.repeat(63) }, { filename: '../x' }, { user: 100 }]) {
		expect((await invoke('POST', '/api/uploads', token, { target: 'demo', size: 1, sha256: hash(bytes(1)), ...changes })).status).toBe(400)
	}
	expect((await invoke('POST', '/api/uploads', token, { target: 'demo', size: uploads.limits.size + 1, sha256: hash(bytes(1)) })).status).toBe(413)
	expect(await stored()).toEqual([])
})

test('chunk framing rejects wrong type, offsets, overlaps and lengths without advancing', async () => {
	const { token } = await principal()
	const value = bytes(uploads.limits.chunk + 1)
	const { body: { id } } = await start(token, value)
	const first = value.slice(0, uploads.limits.chunk)
	for (const offset of ['-1', '01', '1.0', '9007199254740992', ['0', '0']]) {
		expect((await part(token, id, first, 0, { headers: { 'upload-offset': offset } })).status).toBe(400)
	}
	expect((await part(token, id, first, 1)).status).toBe(409)
	expect((await part(token, id, first, 0, { headers: { 'content-type': 'text/plain' } })).status).toBe(415)
	expect((await part(token, id, first, 0, { headers: { 'content-encoding': 'gzip' } })).status).toBe(415)
	expect((await part(token, id, bytes(1))).status).toBe(400)
	expect((await part(token, id, first, 0, { read: async () => bytes(1) })).status).toBe(400)
	expect((await part(token, id, first, 0, { read: async () => { throw Object.assign(new Error('large'), { status: 413 }) } })).status).toBe(413)
	expect((await complete(token, id)).status).toBe(409)
	expect((await inspect(token, id)).body.offset).toBe(0)
	expect((await part(token, id, first)).status).toBe(200)
	expect((await part(token, id, bytes(first.length, 99))).status).toBe(409)
	expect((await part(token, id, bytes(1), uploads.limits.chunk)).status).toBe(200)
	expect((await part(token, id, first)).status).toBe(409)
})

test('a full digest mismatch removes the bytes and cannot become ready', async () => {
	const { token } = await principal()
	const { body: { id } } = await start(token, bytes(19, 1))
	expect((await part(token, id, bytes(19, 2))).status).toBe(200)
	expect((await complete(token, id)).status).toBe(422)
	expect(await stored()).toEqual([])
	expect(names()).toEqual([])
})

test.each(['revoke', 'expiry', 'membership', 'claim', 'ability', 'global'])('authority change during body read: %s denies the pending write', async change => {
	const person = await principal(change === 'global')
	const value = bytes(12)
	const { body: { id } } = await start(person.token, value)
	const entered = deferred<void>()
	const body = deferred<Uint8Array>()
	const pending = part(person.token, id, value, 0, { read: () => { entered.resolve(); return body.promise } })
	await entered.promise
	if (change === 'revoke') await auth.token.revoke(person.user, auth.session.hash(person.token))
	if (change === 'expiry') await db.updateTable('tokens').set({ expiry: new Date(Date.now() - 1).toISOString() }).where('id', '=', auth.session.hash(person.token)).execute()
	if (change === 'membership') await db.deleteFrom('teammates').where('user', '=', person.user).execute()
	if (change === 'claim') await db.deleteFrom('claims').where('team', '=', person.team).execute()
	if (change === 'ability' || change === 'global') await db.updateTable('roles').set({ abilities: '["apps:operate"]' }).where('id', '=', person.role).execute()
	body.resolve(value)
	expect([401, 403]).toContain((await pending).status)
	expect((await stored())[0].offset).toBe(0)
	expect(names()).toEqual([])
})

test('fixed upload expiry is rechecked after a pending body and does not slide', async () => {
	const { token } = await principal()
	const value = bytes(12)
	const { body: { id, expiry } } = await start(token, value)
	const entered = deferred<void>()
	const body = deferred<Uint8Array>()
	const pending = part(token, id, value, 0, { read: () => { entered.resolve(); return body.promise } })
	await entered.promise
	vi.spyOn(Date, 'now').mockReturnValue(expiry)
	body.resolve(value)
	expect((await pending).status).toBe(410)
	expect(await stored()).toEqual([])
	expect(names()).toEqual([])
})

test('one busy writer excludes competing PUT, finalize and cancellation without buffering them', async () => {
	const { token } = await principal()
	const value = bytes(7)
	const { body: { id } } = await start(token, value)
	const entered = deferred<void>()
	const body = deferred<Uint8Array>()
	const pending = part(token, id, value, 0, { read: () => { entered.resolve(); return body.promise } })
	await entered.promise
	const read = vi.fn(async () => value)
	expect((await part(token, id, value, 0, { read })).status).toBe(409)
	expect(read).not.toHaveBeenCalled()
	expect((await complete(token, id)).status).toBe(409)
	expect((await cancel(token, id)).status).toBe(409)
	body.resolve(value)
	expect((await pending).status).toBe(200)
	expect(names()).toEqual([`${id}-0`])
})

test('simultaneous reservations cannot exceed the account quota through different tokens', async () => {
	const { user, token } = await principal()
	const second = await auth.token.create(user, 'Other credential', ['apps:deploy'], { subject: 'app:blog' })
	const outcomes = await Promise.all([start(token, bytes(7)), start(second, bytes(7), 'blog')])
	expect(outcomes.filter(outcome => outcome.status === 201)).toHaveLength(1)
	expect(outcomes.filter(outcome => [429, 503].includes(outcome.status))).toHaveLength(1)
	expect(await stored()).toHaveLength(1)
})

test('ready uploads retain both account quota and global quota', async () => {
	const people = await Promise.all(Array.from({ length: 5 }, () => principal()))
	for (const person of people.slice(0, 4)) {
		const { body: { id } } = await start(person.token, bytes(1))
		await part(person.token, id, bytes(1))
		expect((await complete(person.token, id)).body.state).toBe('ready')
	}
	expect((await start(people[0].token, bytes(1))).status).toBe(429)
	expect((await start(people[4].token, bytes(1))).status).toBe(429)
	expect(await stored()).toHaveLength(4)
})

test('free-space admission includes all unreceived reservations and checks again before writing', async () => {
	const first = await principal()
	const second = await principal()
	const value = bytes(8)
	const { body: { id } } = await start(first.token, value)
	vi.mocked(host.statfs).mockReturnValue({ totalBytes: 1e9, freeBytes: uploads.limits.reserve + 15 })
	expect((await start(second.token, value)).status).toBe(507)
	vi.mocked(host.statfs).mockReturnValue({ totalBytes: 1e9, freeBytes: uploads.limits.reserve + 7 })
	expect((await part(first.token, id, value)).status).toBe(507)
	expect((await stored())[0].offset).toBe(0)
	expect(names()).toEqual([])
})

test('failed writes and failed offset commits retain metadata and recover an uncommitted tail', async () => {
	const { token } = await principal()
	const value = bytes(12)
	const { body: { id } } = await start(token, value)
	vi.mocked(host.writeBytesCreate).mockImplementationOnce((name, value) => { writeFileSync(name, value.slice(0, 1)); throw new Error('injected write failure') })
	expect((await part(token, id, value)).status).toBe(500)
	expect((await stored())[0].offset).toBe(0)
	expect((await inspect(token, id)).body.offset).toBe(0)
	expect(names()).toEqual([])
	await database.sql.raw("CREATE TRIGGER fail_offset BEFORE UPDATE OF offset ON uploads BEGIN SELECT RAISE(ABORT, 'injected metadata failure'); END").execute(db)
	expect((await part(token, id, value)).status).toBe(500)
	expect((await stored())[0].offset).toBe(0)
	expect(readFileSync(path(id))).toEqual(Buffer.from(value))
	await database.sql.raw('DROP TRIGGER fail_offset').execute(db)
	expect((await inspect(token, id)).body.offset).toBe(0)
	expect(names()).toEqual([])
	expect((await part(token, id, value)).status).toBe(200)
})

test('failure to commit ready never reports completion and can safely retry', async () => {
	const { token } = await principal()
	const value = bytes(9)
	const { body: { id } } = await start(token, value)
	await part(token, id, value)
	await database.sql.raw("CREATE TRIGGER fail_ready BEFORE UPDATE OF state ON uploads WHEN NEW.state = 'ready' BEGIN SELECT RAISE(ABORT, 'injected ready failure'); END").execute(db)
	expect((await complete(token, id)).status).toBe(500)
	expect((await stored())[0].state).toBe('receiving')
	await database.sql.raw('DROP TRIGGER fail_ready').execute(db)
	expect((await complete(token, id)).body.state).toBe('ready')
})

test('delete failure keeps a charged deleting reservation until the file is gone', async () => {
	const { token } = await principal()
	const value = bytes(6)
	const { body: { id } } = await start(token, value)
	await part(token, id, value)
	vi.mocked(host.removeFile).mockImplementation(() => { throw new Error('injected removal failure') })
	expect((await cancel(token, id)).status).toBe(500)
	expect((await stored())[0]).toMatchObject({ state: 'deleting', size: 6 })
	expect((await start(token, value)).status).toBe(503)
	expect(await stored()).toHaveLength(1)
	vi.mocked(host.removeFile).mockReset().mockImplementation(actual.removeFile)
	expect((await start(token, value)).status).toBe(201)
	expect(names()).toEqual([])
})

test('restart removes orphan/tail chunks and resumes committed receiving bytes', async () => {
	const { token } = await principal()
	const value = bytes(uploads.limits.chunk + 3)
	const { body: { id } } = await start(token, value)
	await part(token, id, value.slice(0, uploads.limits.chunk))
	writeFileSync(path(id, 1), bytes(2))
	writeFileSync(path('f'.repeat(32)), bytes(3))
	await boot(false)
	expect((await inspect(token, id)).body.offset).toBe(uploads.limits.chunk)
	expect(names()).toEqual([`${id}-0`])
	expect((await part(token, id, value.slice(uploads.limits.chunk), uploads.limits.chunk)).status).toBe(200)
	expect((await complete(token, id)).body.state).toBe('ready')
})

test.each(['missing', 'short', 'ready-corrupt'])('restart invalidates %s committed files before admitting requests', async failure => {
	const { token } = await principal()
	const value = bytes(11)
	const { body: { id } } = await start(token, value)
	await part(token, id, value)
	if (failure === 'ready-corrupt') await complete(token, id)
	if (failure === 'missing') unlinkSync(path(id))
	else writeFileSync(path(id), bytes(failure === 'short' ? 1 : value.length, 5))
	await boot(false)
	expect((await inspect(token, id)).status).toBe(404)
	expect(await stored()).toEqual([])
	expect(names()).toEqual([])
})

test('same-size receiving corruption resumes after restart but fails the final digest', async () => {
	const { token } = await principal()
	const value = bytes(11)
	const { body: { id } } = await start(token, value)
	await part(token, id, value)
	writeFileSync(path(id), bytes(value.length, 1))
	await boot(false)
	expect((await inspect(token, id)).body.offset).toBe(value.length)
	expect((await complete(token, id)).status).toBe(422)
	expect(await stored()).toEqual([])
})

test('restart rehashes correct ready files and expiry reclaims them on a subsequent request', async () => {
	const { token } = await principal()
	const value = bytes(11)
	const { body: { id, expiry } } = await start(token, value)
	await part(token, id, value)
	await complete(token, id)
	await boot(false)
	expect((await inspect(token, id)).body.state).toBe('ready')
	expect(host.sha256Files).toHaveBeenCalled()
	vi.spyOn(Date, 'now').mockReturnValue(expiry)
	expect((await inspect(token, id)).status).toBe(404)
	expect(await stored()).toEqual([])
	expect(names()).toEqual([])
})

test('contamination fails closed and preserves unrelated files', async () => {
	const { token } = await principal()
	const { body: { id } } = await start(token, bytes(1))
	const unrelated = join(root, 'uploads', 'operator-note')
	writeFileSync(unrelated, 'keep this')
	expect((await inspect(token, id)).status).toBe(503)
	expect(readFileSync(unrelated, 'utf8')).toBe('keep this')
	expect(await stored()).toHaveLength(1)
})

test('account/token deletion cannot cascade away storage reservations or permit unsafe rollback', async () => {
	const { user, token } = await principal()
	const { body: { id } } = await start(token, bytes(1))
	await part(token, id, bytes(1))
	await db.deleteFrom('users').where('id', '=', user).execute()
	expect(await stored()).toHaveLength(1)
	await expect(migration.down(db)).rejects.toThrow('Cancel retained uploads')
	expect(names()).toEqual([`${id}-0`])
})


test('simultaneous writers stay bounded by retained upload count and cannot queue a fifth body', async () => {
	const people = await Promise.all(Array.from({ length: 5 }, () => principal()))
	const value = bytes(5)
	const ids: string[] = []
	for (const person of people.slice(0, 4)) ids.push((await start(person.token, value)).body.id)
	const waiting: { promise: ReturnType<typeof part>; body: ReturnType<typeof deferred<Uint8Array>> }[] = []
	for (let index = 0; index < 4; index++) {
		const entered = deferred<void>()
		const body = deferred<Uint8Array>()
		const promise = part(people[index].token, ids[index], value, 0, { read: () => { entered.resolve(); return body.promise } })
		await entered.promise
		waiting.push({ promise, body })
	}
	expect((await start(people[4].token, value)).status).toBe(429)
	const read = vi.fn(async () => value)
	expect((await part(people[0].token, ids[0], value, 0, { read })).status).toBe(409)
	expect(read).not.toHaveBeenCalled()
	for (const item of waiting) item.body.resolve(value)
	expect((await Promise.all(waiting.map(item => item.promise))).map(result => result.status)).toEqual([200, 200, 200, 200])
	expect(await stored()).toHaveLength(4)
})

test('restart preserves a charged deleting row until removal succeeds', async () => {
	const { token } = await principal()
	const value = bytes(4)
	const { body: { id } } = await start(token, value)
	await part(token, id, value)
	vi.mocked(host.removeFile).mockImplementation(() => { throw new Error('injected removal failure') })
	expect((await cancel(token, id)).status).toBe(500)
	await boot(false)
	expect((await inspect(token, id)).status).toBe(404)
	expect(await stored()).toEqual([])
	expect(names()).toEqual([])
})

test('missing finalization bytes cannot become ready and are reconciled on the next request', async () => {
	const { token } = await principal()
	const value = bytes(4)
	const { body: { id } } = await start(token, value)
	await part(token, id, value)
	unlinkSync(path(id))
	expect((await complete(token, id)).status).toBe(500)
	expect((await stored())[0].state).toBe('receiving')
	expect((await inspect(token, id)).status).toBe(404)
	expect(await stored()).toEqual([])
})
