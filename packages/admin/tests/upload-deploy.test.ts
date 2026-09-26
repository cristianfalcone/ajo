import { mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, unlinkSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { createHash } from 'node:crypto'
import type { Request } from 'ajo-kit'
import type { Deployment } from '../src/data'
import { afterEach, beforeEach, expect, test, vi } from 'vitest'
import { migrate } from './database'
import * as migration from '../db/migrations/0006_deployments'

vi.mock('ajo-admin-host', async importOriginal => {
	const actual = await importOriginal<typeof import('ajo-admin-host')>()
	return { ...actual, writePipe: vi.fn(actual.writePipe), readText: vi.fn(actual.readText), sha256Files: vi.fn(actual.sha256Files) }
})

let root: string
let wire: string
let results: string
let database: typeof import('ajo-kit/database')
let auth: typeof import('ajo-kit-auth')
let host: typeof import('ajo-admin-host')
let actual: typeof import('ajo-admin-host')
let handle: Awaited<ReturnType<typeof import('ajo-kit/server')['create']>>
let db: ReturnType<typeof import('../src/data')['db']>
const value = new Uint8Array([0, 1, 128, 255, 17])
const hash = createHash('sha256').update(value).digest('hex')
const intents = () => db.selectFrom('deployments').selectAll().execute()
const sources = () => db.selectFrom('uploads').selectAll().execute()
const wires = () => vi.mocked(host.writePipe).mock.calls.map(call => call[1])

async function boot(fresh: boolean) {
	if (!fresh) await database.close()
	vi.resetModules()
	database = await import('ajo-kit/database')
	database.connect(join(root, 'database.sqlite'))
	db = (await import('../src/data')).db()
	if (fresh) await migrate(db)
	auth = await import('ajo-kit-auth')
	auth.configure(() => db)
	host = await import('ajo-admin-host')
	actual = await vi.importActual<typeof import('ajo-admin-host')>('ajo-admin-host')
	// The regular test wire records complete writes; production uses the FIFO adapter.
	vi.mocked(host.writePipe).mockReset().mockImplementation((path, text) => writeFileSync(path, text))
	vi.mocked(host.readText).mockReset().mockImplementation(actual.readText)
	vi.mocked(host.sha256Files).mockReset().mockImplementation(actual.sha256Files)
	const { create } = await import('ajo-kit/server')
	handle = await create(() => '', {
		routes: {},
		handlers: {
			'/src/(app)/uploads/handler.ts': () => import('../src/(app)/uploads/handler'),
			'/src/(app)/uploads/[id]/handler.ts': () => import('../src/(app)/uploads/[id]/handler'),
			'/src/(app)/uploads/[id]/deploy/handler.ts': () => import('../src/(app)/uploads/[id]/deploy/handler'),
		},
		wares: {
			'/src/wares.ts': async () => ({ default: [auth.wares.session(), auth.wares.csrf] }),
			'/src/(app)/wares.ts': async () => ({ default: [auth.auth()] }),
		},
	})
}

beforeEach(async () => {
	root = mkdtempSync(join(tmpdir(), 'admin-deploy-'))
	wire = join(root, 'ops', 'requests')
	results = join(root, 'ops', 'deploy')
	mkdirSync(results, { recursive: true })
	writeFileSync(wire, '')
	process.env.AJO_ROOT = root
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
	const user = (await db.insertInto('users').values({ email: `${Math.random()}@deploy.test`, name: 'Developer', password: null, verified: null }).returning('id').executeTakeFirstOrThrow()).id
	const role = (await db.selectFrom('roles').select('id').where('name', '=', owner ? 'owner' : 'developer').executeTakeFirstOrThrow()).id
	if (owner) await db.insertInto('members').values({ user, role }).execute()
	const team = await auth.team.create(`team-${user}`)
	await auth.team.join(team, user, role)
	for (const subject of ['app:demo', 'app:blog', 'app:admin', 'app:host']) await auth.team.claim(team, subject)
	const token = await auth.token.create(user, 'Deploy', ['apps:deploy'], { subject: 'app:demo' })
	return { user, role, team, token }
}

const invoke = async (method: string, target: string, token?: string, body?: unknown, headers: Request['headers'] = {}) => {
	const raw = body instanceof Uint8Array ? body : body === undefined ? new Uint8Array() : new TextEncoder().encode(JSON.stringify(body))
	const response = await handle({
		method, target, path: target, originalUrl: target, params: {}, query: {},
		headers: {
			...(token && { authorization: `Bearer ${token}` }),
			...(body !== undefined && { 'content-type': body instanceof Uint8Array ? 'application/octet-stream' : 'application/json', 'content-length': String(raw.length) }),
			...headers,
		},
		read: async limit => {
			if (raw.length > limit) throw Object.assign(new Error('Body too large'), { status: 413 })
			return raw
		},
	})
	return { status: response.statusCode, body: response.body ? JSON.parse(String(response.body)) : null, headers: response.headers }
}
const start = (token: string, target = 'demo') => invoke('POST', '/api/uploads', token, { target, size: value.length, sha256: hash })
const put = (token: string, id: string) => invoke('PUT', `/api/uploads/${id}`, token, value, { 'upload-offset': '0' })
const cancel = (token: string, id: string) => invoke('DELETE', `/api/uploads/${id}`, token)
const status = (token: string, id: string) => invoke('GET', `/api/uploads/${id}/deploy`, token)
const submit = (token: string, id: string, body?: unknown) => invoke('POST', `/api/uploads/${id}/deploy`, token, body)
const ready = async (token: string, target = 'demo') => {
	const { body: { id } } = await start(token, target)
	expect((await put(token, id)).body.offset).toBe(value.length)
	return id as string
}
const chunk = (id: string) => join(root, 'uploads', `${id}-0`)

async function receipt(id: string, changes: Record<string, string> = {}, transform: (text: string) => string = text => text) {
	const row = await db.selectFrom('deployments').selectAll().where('id', '=', id).executeTakeFirstOrThrow()
	const now = String(Math.floor(Date.now() / 1000))
	const fields = { schema: 'ajo.deploy.result/v1', id, target: row.target, size: String(row.size), sha256: row.sha256, deadline: String(row.deadline), generated: now, state: 'running', detail: 'working', version: '', finished: '0', ...changes }
	const text = Object.entries(fields).map(([key, item]) => `${key}\t${item}\n`).join('')
	writeFileSync(join(results, `${id}.tsv`), transform(text))
}
const success = (id: string) => receipt(id, { state: 'succeeded', detail: 'ready', version: 'v1789379400', finished: String(Math.floor(Date.now() / 1000)) })

test('complete source creates a durable bound intent and sends the exact six-field stable tuple', async () => {
	const { token, user } = await principal()
	const id = await ready(token, 'staging.demo')
	const response = await submit(token, id)
	expect(response.status).toBe(202)
	expect(response.body).toMatchObject({ id, target: 'staging.demo', size: value.length, sha256: hash, state: 'submitted', detail: 'awaiting_host', finished: 0, version: '' })
	expect(response.body.deadline).toBe(Math.floor(response.body.created / 1000) + 120)
	expect(response.headers.get('cache-control')).toBe('no-store')
	expect(response.body).not.toHaveProperty('user')
	expect(response.body).not.toHaveProperty('token')
	expect(JSON.stringify(response.body)).not.toContain(root)
	const row = (await intents())[0]
	expect(row).toMatchObject({ id, user, target: 'staging.demo', size: value.length, sha256: hash })
	expect(row.token).toBe(auth.session.hash(token))
	expect(readFileSync(wire, 'utf8')).toBe(`ajo.deploy.request/v1\t${id}\tstaging.demo\t${value.length}\t${hash}\t${row.deadline}\n`)
	expect(wires()[0].trimEnd().split('\t')).toHaveLength(6)
	expect((await status(token, id)).body.state).toBe('submitted')
	expect(wires()).toHaveLength(1)
	expect((await submit(token, id)).status).toBe(202)
	expect(wires()).toEqual([wires()[0], wires()[0]])
	expect(await intents()).toHaveLength(1)
})

test('submission requires every byte and takes its tuple only from the stored reservation', async () => {
	const { token } = await principal()
	const { body: { id } } = await start(token)
	expect((await submit(token, id)).status).toBe(409)
	expect(await intents()).toEqual([])
	await put(token, id)
	const response = await submit(token, id, { target: 'blog', size: 1, sha256: 'f'.repeat(64), id: 'f'.repeat(32) })
	expect(response.status).toBe(202)
	expect(response.body).toMatchObject({ id, target: 'demo', size: value.length, sha256: hash })
	expect(wires()).toEqual([`ajo.deploy.request/v1\t${id}\tdemo\t${value.length}\t${hash}\t${response.body.deadline}\n`])
})

test.each(['declared', 'restart'])('a %s digest mismatch found at submission discards the source and records nothing', async when => {
	const { token } = await principal()
	const { body: { id } } = await (when === 'declared' ? invoke('POST', '/api/uploads', token, { target: 'demo', size: value.length, sha256: createHash('sha256').update('other').digest('hex') }) : start(token))
	await put(token, id)
	if (when === 'restart') {
		writeFileSync(chunk(id), new Uint8Array(value.length).fill(9))
		await boot(false)
	}
	const response = await submit(token, id)
	expect(response.status).toBe(422)
	expect(response.body.message).toMatch(/nothing was submitted/)
	expect(await intents()).toEqual([])
	expect(await sources()).toEqual([])
	expect(readdirSync(join(root, 'uploads'))).toEqual([])
	expect(wires()).toEqual([])
})

test('an unreadable source fails submission without intent and the next request reconciles it', async () => {
	const { token } = await principal()
	const id = await ready(token)
	unlinkSync(chunk(id))
	expect((await submit(token, id)).status).toBe(500)
	expect(await intents()).toEqual([])
	expect(wires()).toEqual([])
	expect(await sources()).toHaveLength(1)
	expect((await cancel(token, id)).status).toBe(404)
	expect(await sources()).toEqual([])
})

test.each(['admin', 'host', 'staging.admin', 'preview.host'])('protected target %s is refused before intent/FIFO', async target => {
	const { user } = await principal(true)
	const base = target.split('.').at(-1)!
	const token = await auth.token.create(user, 'Protected', ['apps:deploy'], { subject: `app:${base}` })
	const id = await ready(token, target)
	expect((await submit(token, id)).status).toBe(403)
	expect(await intents()).toEqual([])
	expect(wires()).toEqual([])
	expect(host.sha256Files).not.toHaveBeenCalled()
})

test.each(['claim', 'global'])('%s lost before the first submission or cancel is refused by the request check', async change => {
	const person = await principal(change === 'global')
	const id = await ready(person.token)
	if (change === 'claim') await db.deleteFrom('claims').where('team', '=', person.team).execute()
	if (change === 'global') await db.updateTable('roles').set({ abilities: '[]' }).where('id', '=', person.role).execute()
	expect((await submit(person.token, id)).status).toBe(403)
	expect((await cancel(person.token, id)).status).toBe(403)
	expect(await intents()).toEqual([])
	expect(await sources()).toHaveLength(1)
	expect(readdirSync(join(root, 'uploads'))).toEqual([`${id}-0`])
	expect(host.sha256Files).not.toHaveBeenCalled()
})

test('only original account/token/current App authority can submit or see persisted intent', async () => {
	const owner = await principal(true)
	const other = await principal()
	const id = await ready(owner.token)
	await submit(owner.token, id)
	const sibling = await auth.token.create(owner.user, 'Sibling', ['apps:deploy'], { subject: 'app:demo' })
	const blog = await auth.token.create(owner.user, 'Blog', ['apps:deploy'], { subject: 'app:blog' })
	for (const token of [other.token, sibling, blog]) {
		expect((await submit(token, id)).status).toBe(404)
		expect((await status(token, id)).status).toBe(404)
	}
	const global = await auth.token.create(owner.user, 'Global', ['*'])
	expect((await submit(global, id)).status).toBe(403)
	expect((await status(global, id)).status).toBe(403)
	const cookie = await auth.session.create(owner.user)
	let header = ''
	auth.cookie.write({ setHeader: (_: string, value: unknown) => { header = String(value).split(';')[0] } } as never, cookie)
	expect((await invoke('GET', `/api/uploads/${id}/deploy`, undefined, undefined, { cookie: header })).status).toBe(403)
	expect((await invoke('GET', `/api/uploads/${id}/deploy`, 'invalid', undefined, { cookie: header })).status).toBe(401)
	expect(wires()).toHaveLength(1)
})

test.each(['revocation', 'account', 'membership', 'claim', 'global'])('later %s change denies retry/status and keeps cleanup ownership', async change => {
	const person = await principal(change === 'global')
	const id = await ready(person.token)
	await submit(person.token, id)
	if (change === 'revocation') await auth.token.revoke(person.user, auth.session.hash(person.token))
	if (change === 'account') await db.deleteFrom('users').where('id', '=', person.user).execute()
	if (change === 'membership') await db.deleteFrom('teammates').where('user', '=', person.user).execute()
	if (change === 'claim') await db.deleteFrom('claims').where('team', '=', person.team).execute()
	if (change === 'global') await db.updateTable('roles').set({ abilities: '[]' }).where('id', '=', person.role).execute()
	expect([401, 403]).toContain((await submit(person.token, id)).status)
	expect([401, 403]).toContain((await status(person.token, id)).status)
	expect(wires()).toHaveLength(1)
	expect(await intents()).toHaveLength(1)
	expect(await sources()).toHaveLength(1)
})

test.each(['admission', 'receipt'].flatMap(stage => ['claim', 'token', 'global', 'account'].map(change => ({ stage, change }))))('$change lost during $stage is rechecked before the FIFO write', async ({ stage, change }) => {
	const { token, team, role, user } = await principal(change === 'global')
	const id = await ready(token)
	if (stage === 'receipt') {
		await submit(token, id)
		await receipt(id)
	}
	const event = stage === 'admission' ? 'INSERT' : 'UPDATE OF state'
	const revoke = change === 'token' ? `DELETE FROM tokens WHERE id = '${auth.session.hash(token)}'`
		: change === 'global' ? `UPDATE roles SET abilities = '[]' WHERE id = ${role}`
		: change === 'account' ? `DELETE FROM users WHERE id = ${user}`
		: `DELETE FROM claims WHERE team = ${team}`
	await database.sql.raw(`CREATE TRIGGER revoke_deploy AFTER ${event} ON deployments BEGIN ${revoke}; END`).execute(db)
	expect((await submit(token, id)).status).toBe(change === 'token' || change === 'account' ? 401 : 403)
	expect(wires()).toHaveLength(stage === 'admission' ? 0 : 1)
	expect((await intents())[0].state).toBe(stage === 'admission' ? 'submitted' : 'running')
	expect(await sources()).toHaveLength(1)
})

test('concurrent observations and explicit retries do not contend on an existing intent', async () => {
	const { token } = await principal()
	const id = await ready(token)
	await submit(token, id)
	await receipt(id)
	const outcomes = await Promise.all([status(token, id), status(token, id), submit(token, id), submit(token, id)])
	expect(outcomes.map(value => value.status)).toEqual([200, 200, 202, 202])
	expect(outcomes.every(value => value.body.id === id && value.body.state === 'running')).toBe(true)
	expect(wires()).toEqual([wires()[0], wires()[0], wires()[0]])
	expect(await intents()).toHaveLength(1)
})

test('no FIFO write occurs unless intent insertion and commit succeed', async () => {
	const { token } = await principal()
	const id = await ready(token)
	await database.sql.raw("CREATE TRIGGER fail_intent BEFORE INSERT ON deployments BEGIN SELECT RAISE(ABORT, 'injected intent failure'); END").execute(db)
	expect((await submit(token, id)).status).toBe(500)
	expect(wires()).toEqual([])
	expect(await intents()).toEqual([])
	expect((await sources())[0].offset).toBe(value.length)
	await database.sql.raw('DROP TRIGGER fail_intent').execute(db)
	expect((await submit(token, id)).status).toBe(202)
	expect(wires()).toHaveLength(1)
})

test('FIFO failure retains intent/source, GET stays read-only and explicit retry uses identical tuple', async () => {
	const { token } = await principal()
	const id = await ready(token)
	vi.mocked(host.writePipe).mockImplementationOnce(() => { throw new Error('injected unavailable FIFO') })
	expect((await submit(token, id)).status).toBe(503)
	const [first] = await intents()
	expect(first.state).toBe('submitted')
	expect((await cancel(token, id)).status).toBe(409)
	expect((await status(token, id)).body.state).toBe('submitted')
	expect(wires()).toHaveLength(1)
	expect((await submit(token, id)).status).toBe(202)
	expect(wires()[1]).toBe(wires()[0])
	expect((await intents())[0]).toEqual(first)
})

test('running and terminal receipts persist; success survives source cleanup and terminal replay never resends', async () => {
	const { token } = await principal()
	const id = await ready(token)
	await submit(token, id)
	await receipt(id)
	expect((await status(token, id)).body.state).toBe('running')
	expect((await cancel(token, id)).status).toBe(409)
	await success(id)
	const outcome = await status(token, id)
	expect(outcome.body).toMatchObject({ state: 'succeeded', version: 'v1789379400', detail: 'ready', finished: expect.any(Number) })
	expect(outcome.body.finished).toBe(Math.floor(Date.now() / 1000) * 1000)
	expect((await cancel(token, id)).status).toBe(204)
	expect(await sources()).toEqual([])
	await receipt(id, { generated: '1', state: 'running' })
	expect((await status(token, id)).body).toEqual(outcome.body)
	expect((await submit(token, id)).status).toBe(200)
	expect(wires()).toHaveLength(1)
	expect(await intents()).toHaveLength(1)
})

test.each(['failed', 'refused', 'interrupted'])('terminal %s is honest and never promoted to success', async state => {
	const { token } = await principal()
	const id = await ready(token)
	await submit(token, id)
	await receipt(id, { state, detail: 'stopped', finished: String(Math.floor(Date.now() / 1000)) })
	expect((await status(token, id)).body.state).toBe(state)
	expect((await submit(token, id)).body.state).toBe(state)
	expect(wires()).toHaveLength(1)
	expect((await cancel(token, id)).status).toBe(204)
})

test.each([
	['id', 'f'.repeat(32)], ['target', 'blog'], ['size', '6'], ['sha256', 'f'.repeat(64)], ['deadline', '1'],
	['generated', '1'], ['generated', '9999999999999'], ['generated', '1.5'], ['state', 'submitted'], ['detail', 'raw shell output'],
	['detail', 'Uppercase'], ['version', 'latest'], ['version', 'v01'], ['version', 'v1234567890123'], ['finished', '1'],
])('receipt field %s=%s fails closed without changing intent', async (key, item) => {
	const { token } = await principal()
	const id = await ready(token)
	await submit(token, id)
	await receipt(id, { [key]: item })
	expect((await status(token, id)).status).toBe(503)
	expect((await submit(token, id)).status).toBe(503)
	expect((await intents())[0].state).toBe('submitted')
	expect(wires()).toHaveLength(1)
})

test.each(['size', 'deadline'] as const)('receipt %s requires the frozen canonical decimal representation', async field => {
	const { token } = await principal()
	const id = await ready(token)
	await submit(token, id)
	const value = String((await intents())[0][field])
	for (const text of [`0${value}`, `+${value}`, `${value}.0`, `${value}e0`, ` ${value}`, `${value} `]) {
		await receipt(id, { [field]: text })
		expect((await status(token, id)).status).toBe(503)
	}
	expect((await intents())[0].state).toBe('submitted')
	expect(wires()).toHaveLength(1)
})

test.each(['duplicate', 'unknown', 'missing', 'extra-tab', 'oversize', 'empty'])('malformed %s receipt cannot acknowledge work', async failure => {
	const { token } = await principal()
	const id = await ready(token)
	await submit(token, id)
	await receipt(id, {}, text => {
		if (failure === 'duplicate') return text + `id\t${id}\n`
		if (failure === 'unknown') return text + 'secret\tprivate\n'
		if (failure === 'missing') return text.replace('version\t\n', '')
		if (failure === 'extra-tab') return text.replace('detail\tworking', 'detail\tworking\textra')
		if (failure === 'oversize') return text + 'a'.repeat(8192)
		return ''
	})
	expect((await status(token, id)).status).toBe(503)
	expect((await intents())[0].state).toBe('submitted')
})

test('successful receipt needs a version and terminal timestamps must be coherent', async () => {
	const { token } = await principal()
	const id = await ready(token)
	await submit(token, id)
	const now = String(Math.floor(Date.now() / 1000))
	for (const changes of [
		{ state: 'succeeded', finished: now },
		{ state: 'failed', finished: '0' },
		{ state: 'failed', finished: String(Number(now) + 1) },
	]) {
		await receipt(id, changes)
		expect((await status(token, id)).status).toBe(503)
	}
	expect((await intents())[0].state).toBe('submitted')
})

test('missing leaf is unconfirmed; missing capability, wrong type and IO errors are errors', async () => {
	const { token } = await principal()
	const id = await ready(token)
	await submit(token, id)
	expect((await status(token, id)).body.state).toBe('submitted')
	rmSync(results, { recursive: true })
	expect((await status(token, id)).status).toBe(503)
	mkdirSync(results)
	mkdirSync(join(results, `${id}.tsv`))
	expect((await status(token, id)).status).toBe(503)
	rmSync(join(results, `${id}.tsv`), { recursive: true })
	await receipt(id)
	vi.mocked(host.readText).mockImplementationOnce(() => { throw new Error('injected read failure') })
	expect((await status(token, id)).status).toBe(503)
	expect((await intents())[0].state).toBe('submitted')
})

test('failure to persist a host outcome cannot falsely acknowledge or release the source pin', async () => {
	const { token } = await principal()
	const id = await ready(token)
	await submit(token, id)
	await success(id)
	await database.sql.raw("CREATE TRIGGER fail_outcome BEFORE UPDATE OF state ON deployments BEGIN SELECT RAISE(ABORT, 'injected outcome failure'); END").execute(db)
	expect((await status(token, id)).status).toBe(500)
	expect((await cancel(token, id)).status).toBe(409)
	expect((await intents())[0].state).toBe('submitted')
	expect(await sources()).toHaveLength(1)
	await database.sql.raw('DROP TRIGGER fail_outcome').execute(db)
	expect((await status(token, id)).body.state).toBe('succeeded')
	expect((await cancel(token, id)).status).toBe(204)
})

test('pending pin survives expiry, restart and missing committed files until host terminal', async () => {
	const { token } = await principal()
	const id = await ready(token)
	await submit(token, id)
	const expiry = (await sources())[0].expiry
	vi.spyOn(Date, 'now').mockReturnValue(expiry + 1)
	expect((await put(token, id)).status).toBe(409)
	expect((await cancel(token, id)).status).toBe(409)
	unlinkSync(chunk(id))
	await boot(false)
	expect((await status(token, id)).body.state).toBe('submitted')
	expect((await cancel(token, id)).status).toBe(409)
	expect(await sources()).toHaveLength(1)
	expect(wires()).toHaveLength(0)
	await receipt(id, { state: 'interrupted', detail: 'source_missing', finished: String(Math.floor(Date.now() / 1000)) })
	expect((await status(token, id)).body.state).toBe('interrupted')
	expect((await cancel(token, id)).status).toBe(410)
	expect(await sources()).toEqual([])
	expect(await intents()).toHaveLength(1)
})

test('explicit retry after dispatch deadline uses the original deadline; GET does not dispatch', async () => {
	const { token } = await principal()
	const id = await ready(token)
	await submit(token, id)
	const row = (await intents())[0]
	vi.spyOn(Date, 'now').mockReturnValue((row.deadline + 10) * 1000)
	expect((await status(token, id)).body.state).toBe('submitted')
	expect(wires()).toHaveLength(1)
	expect((await submit(token, id)).status).toBe(202)
	expect(wires()[1]).toBe(wires()[0])
	expect((await intents())[0].deadline).toBe(row.deadline)
	await receipt(id, { state: 'refused', detail: 'deadline_expired', finished: String(Math.floor(Date.now() / 1000)) })
	expect((await submit(token, id)).body.state).toBe('refused')
	expect(wires()).toHaveLength(2)
})

test('simultaneous submissions share one persisted identity', async () => {
	const { token } = await principal()
	const id = await ready(token)
	const outcomes = await Promise.all([submit(token, id), submit(token, id)])
	expect(outcomes.some(item => item.status === 202)).toBe(true)
	expect(outcomes.every(item => [202, 409, 503].includes(item.status))).toBe(true)
	expect(await intents()).toHaveLength(1)
	expect(await sources()).toHaveLength(1)
	expect(wires().every(line => line === wires()[0])).toBe(true)
})

const seed = async (count: number, owner: number | undefined, finished = Math.floor(Date.now() / 1000) * 1000, pending = false) => {
	const created = Date.now() - 1000
	const rows: Deployment[] = Array.from({ length: count }, (_, index) => ({
		id: (index + 1).toString(16).padStart(32, '0'), user: owner ?? 1000 + index, token: 'a'.repeat(64), target: 'demo', size: value.length, sha256: hash,
		created, deadline: Math.floor(created / 1000) + 120, state: pending ? 'submitted' : 'failed', detail: pending ? 'awaiting_host' : 'test_failure', version: '', finished: pending ? 0 : finished,
	}))
	await db.insertInto('deployments').values(rows).execute()
}

test('account receipt quota includes terminal rows until their one-hour retention expires', async () => {
	const { user, token } = await principal()
	const id = await ready(token)
	await seed(16, user)
	for (let attempt = 0; attempt < 3; attempt++) expect((await submit(token, id)).status).toBe(429)
	expect(wires()).toEqual([])
	// Refused retries never reread the source; only the admitted submission hashes it.
	expect(host.sha256Files).not.toHaveBeenCalled()
	await db.updateTable('deployments').set({ finished: Date.now() - 3600001 }).where('id', '=', '0'.repeat(31) + '1').execute()
	expect((await submit(token, id)).status).toBe(202)
	expect(await intents()).toHaveLength(16)
	expect(host.sha256Files).toHaveBeenCalledOnce()
})

test('global quota bounds all retained receipts and never prunes pending intents', async () => {
	const { token } = await principal()
	const id = await ready(token)
	await seed(256, undefined, 0, true)
	await db.updateTable('deployments').set({ created: 1, deadline: 2 }).execute()
	expect((await submit(token, id)).status).toBe(429)
	expect(await intents()).toHaveLength(256)
	expect(wires()).toEqual([])
	await db.updateTable('deployments').set({ state: 'failed', finished: Date.now() - 3600001 }).where('id', '=', '0'.repeat(31) + '1').execute()
	expect((await submit(token, id)).status).toBe(202)
	expect(await intents()).toHaveLength(256)
})

test('terminal receipt ages out after one hour but pending receipt stays queryable', async () => {
	const { token } = await principal()
	const id = await ready(token)
	await submit(token, id)
	const created = (await intents())[0].created
	vi.spyOn(Date, 'now').mockReturnValue(created + 3600001)
	expect((await status(token, id)).body.state).toBe('submitted')
	await success(id)
	const finished = (await status(token, id)).body.finished
	vi.spyOn(Date, 'now').mockReturnValue(finished + 3600001)
	expect((await status(token, id)).status).toBe(404)
	expect(await intents()).toEqual([])
})

test('rollback refuses unresolved intent and account deletion cannot erase its source pin', async () => {
	const { user, token } = await principal()
	const id = await ready(token)
	await submit(token, id)
	await db.deleteFrom('users').where('id', '=', user).execute()
	expect(await intents()).toHaveLength(1)
	await expect(migration.down(db)).rejects.toThrow('Resolve pending deployments')
	await db.updateTable('deployments').set({ state: 'interrupted', finished: Date.now(), detail: 'host_interrupted' }).execute()
	await expect(migration.down(db)).resolves.toBeUndefined()
})

test('stable typed writer is separate from lifecycle verbs', async () => {
	const ops = await import('../src/ops')
	expect(ops.VERBS).not.toContain('deploy')
	const row = { id: 'a'.repeat(32), target: 'staging.demo', size: value.length, sha256: hash, deadline: 1800000000 }
	ops.deploy(row)
	expect(wires()).toEqual([`ajo.deploy.request/v1\t${row.id}\t${row.target}\t${row.size}\t${row.sha256}\t${row.deadline}\n`])
})


test('cancellation racing initial submission either removes the source or preserves a pinned intent', async () => {
	const { token } = await principal()
	const id = await ready(token)
	const [posted, removed] = await Promise.all([submit(token, id), cancel(token, id)])
	if (posted.status === 202) {
		expect([409, 503]).toContain(removed.status)
		expect(await intents()).toHaveLength(1)
		expect(await sources()).toHaveLength(1)
		expect(wires()).toHaveLength(1)
	} else {
		expect([404, 409, 503]).toContain(posted.status)
		expect(removed.status).toBe(204)
		expect(await intents()).toEqual([])
		expect(await sources()).toEqual([])
		expect(wires()).toEqual([])
	}
})

test('upload maintenance persists host terminal and expires the source without status refresh', async () => {
	const { token } = await principal()
	const other = await principal()
	const id = await ready(token)
	await submit(token, id)
	await success(id)
	const expiry = (await sources())[0].expiry
	vi.spyOn(Date, 'now').mockReturnValue(expiry + 1)
	const created = await start(other.token)
	expect(created.status).toBe(201)
	expect((await intents())[0].state).toBe('succeeded')
	expect((await sources()).map(row => row.id)).toEqual([created.body.id])
	expect(wires()).toHaveLength(1)
	expect((await status(token, id)).body.state).toBe('succeeded')
})

test.each(['revocation', 'account'])('maintenance releases a terminal source after originating %s loss without disclosing its receipt', async change => {
	const owner = await principal()
	const other = await principal()
	const id = await ready(owner.token)
	await submit(owner.token, id)
	await success(id)
	if (change === 'revocation') await auth.token.revoke(owner.user, auth.session.hash(owner.token))
	else await db.deleteFrom('users').where('id', '=', owner.user).execute()
	vi.spyOn(Date, 'now').mockReturnValue((await sources())[0].expiry + 1)
	await boot(false)
	const response = await start(other.token)
	expect(response.status).toBe(201)
	expect(JSON.stringify(response.body)).not.toContain(id)
	expect((await intents())[0]).toMatchObject({ id, state: 'succeeded', user: owner.user })
	expect((await sources()).map(row => row.id)).toEqual([response.body.id])
	expect((await status(owner.token, id)).status).toBe(401)
	expect((await status(other.token, id)).status).toBe(404)
	expect(wires()).toEqual([])
})

test('missing durable outcome keeps a revoked source pending beyond expiry and deadline during recovery', async () => {
	const owner = await principal()
	const other = await principal()
	const id = await ready(owner.token)
	await submit(owner.token, id)
	await auth.token.revoke(owner.user, auth.session.hash(owner.token))
	vi.spyOn(Date, 'now').mockReturnValue((await sources())[0].expiry + 1)
	await boot(false)
	expect((await start(other.token)).status).toBe(201)
	expect((await intents())[0]).toMatchObject({ id, state: 'submitted', finished: 0 })
	expect((await sources()).find(row => row.id === id)?.offset).toBe(value.length)
	expect(readFileSync(join(root, 'uploads', `${id}-0`))).toEqual(Buffer.from(value))
	expect(wires()).toEqual([])
})

test.each(['parse', 'read', 'directory'])('maintenance %s failure stops expiry cleanup and preserves the source pin', async failure => {
	const owner = await principal()
	const other = await principal()
	const id = await ready(owner.token)
	await submit(owner.token, id)
	await success(id)
	vi.spyOn(Date, 'now').mockReturnValue((await sources())[0].expiry + 1)
	if (failure === 'parse') await receipt(id, { target: 'blog' })
	if (failure === 'read') vi.mocked(host.readText).mockImplementationOnce(() => { throw new Error('injected read failure') })
	if (failure === 'directory') rmSync(results, { recursive: true })
	expect((await start(other.token)).status).toBe(503)
	expect((await intents())[0].state).toBe('submitted')
	expect((await sources()).map(row => row.id)).toEqual([id])
	expect(readFileSync(join(root, 'uploads', `${id}-0`))).toEqual(Buffer.from(value))
	expect(wires()).toHaveLength(1)
})

test('concurrent status and maintenance can persist the same terminal receipt without regression', async () => {
	const { token } = await principal()
	const other = await principal()
	const id = await ready(token)
	await submit(token, id)
	await success(id)
	vi.spyOn(Date, 'now').mockReturnValue((await sources())[0].expiry + 1)
	const [observed, source] = await Promise.all([status(token, id), start(other.token)])
	expect(observed.status).toBe(200)
	expect(observed.body.state).toBe('succeeded')
	expect(source.status).toBe(201)
	expect((await sources()).map(row => row.id)).toEqual([source.body.id])
	expect((await intents())[0].state).toBe('succeeded')
	await receipt(id)
	expect((await status(token, id)).body.state).toBe('succeeded')
	expect(wires()).toHaveLength(1)
})

const barrier = () => {
	let release!: () => void
	const promise = new Promise<void>(resolve => { release = resolve })
	return { promise, release }
}

test.each(['active', 'entering'])('maintenance preserves a deployment whose source request is %s', async phase => {
	const clock = vi.spyOn(Date, 'now').mockReturnValue(Date.now())
	const owner = await principal(true)
	const other = await principal()
	if (phase === 'active') {
		// Earlier expired rows make maintenance yield to real SQL cleanup before this source.
		for (let index = 0; index < 3; index++) await ready((await principal()).token)
		clock.mockReturnValue(Date.now() + 1000)
	}
	const id = await ready(owner.token)
	const rows = await sources()
	const source = rows.find(row => row.id === id)!
	const entered = barrier()
	const admit = barrier()
	const snapshot = barrier()
	const clean = barrier()
	const executor = db.getExecutor()
	const execute = executor.executeQuery.bind(executor)
	let admitting = false
	let cleaning = false
	// Keep SQL, transactions and returned rows real; delay only the chosen promise boundary.
	vi.spyOn(executor, 'executeQuery').mockImplementation(async (...args) => {
		const result = await execute(...args)
		const sql = args[0].sql
		const boundary = phase === 'active'
			? sql === 'select "id" from "deployments" where "id" = ? and "state" in (?, ?)'
			: sql.includes('from "uploads" where "id" = ? and "user" = ? and "token" = ?')
		if (!admitting && boundary) {
			admitting = true
			entered.release()
			await admit.promise
		} else if (admitting && !cleaning && sql === 'select "id" from "deployments" where "state" in (?, ?)') {
			cleaning = true
			expect(result.rows).toEqual([])
			snapshot.release()
			if (phase === 'entering') await clean.promise
			else admit.release()
		}
		return result
	})
	vi.mocked(host.writePipe).mockImplementation((path, text) => {
		writeFileSync(path, text)
		clock.mockReturnValue(source.expiry + 1)
	})
	const deploying = submit(owner.token, id)
	await entered.promise
	if (phase === 'active') clock.mockReturnValue(Math.min(...rows.map(row => row.expiry)) + 1)
	const maintenance = start(other.token)
	await snapshot.promise
	if (phase === 'entering') admit.release()
	const deployment = await deploying
	clean.release()
	// The source lock precedes the owner lookup, so no request is ever outside maintenance's snapshot.
	expect(deployment.status).toBe(202)
	expect((await maintenance).status).toBe(201)
	expect(wires()).toHaveLength(1)
	expect((await intents())[0]).toMatchObject({ id, state: 'submitted' })
	expect((await sources()).some(row => row.id === id)).toBe(true)
	expect(readFileSync(join(root, 'uploads', `${id}-0`))).toEqual(Buffer.from(value))
})


test.each(['succeeded', 'failed'] as const)('the token client uses the real upload and receipt routes after lost replies: %s', async state => {
	const { uploader } = await import('../../ajo-kit-server/src/upload.ts')
	const { token } = await principal()
	const credential = join(root, 'credential')
	const archive = join(root, 'client.oci')
	const bytes = new Uint8Array(512 * 1024 + 13).fill(173)
	writeFileSync(credential, token, { mode: 0o600 })
	writeFileSync(archive, bytes)
	const requests: string[] = []
	const messages: string[] = []
	let lost = false
	const transport: typeof globalThis.fetch = async (input, options) => {
		const url = new URL(String(input))
		expect(url.origin).toBe('https://panel.example.com')
		expect(options?.redirect).toBe('error')
		const headers = Object.fromEntries(new Headers(options?.headers))
		expect(headers.authorization).toBe(`Bearer ${token}`)
		const body = typeof options?.body === 'string' ? JSON.parse(options.body) : options?.body instanceof Uint8Array ? options.body : undefined
		const method = options?.method ?? 'GET'
		requests.push(`${method} ${url.pathname}`)
		const response = await invoke(method, url.pathname, token, body, headers)
		if (method === 'PUT' && !lost) {
			lost = true
			expect(response.status).toBe(200)
			throw new Error('fixture: reply lost after committed chunk')
		}
		if (method === 'POST' && url.pathname.endsWith('/deploy')) {
			expect(response.status).toBe(202)
			const id = response.body.id
			const source = (await sources())[0]
			expect(source.sha256).toBe(createHash('sha256').update(bytes).digest('hex'))
			expect(source.offset).toBe(bytes.length)
			await receipt(id, { state, detail: state === 'succeeded' ? 'ready' : 'previous_restored', version: 'v1789379400', finished: String(Math.floor(Date.now() / 1000)) })
			throw new Error('fixture: reply lost after host accepted deployment')
		}
		return new Response(response.body === null ? null : JSON.stringify(response.body), { status: response.status, headers: { 'Content-Type': 'application/json' } })
	}
	const client = uploader('https://panel.example.com', credential, 'demo', { fetch: transport, sleep: async () => {}, report: message => messages.push(message) })
	if (state === 'succeeded') await expect(client.send(archive)).resolves.toMatchObject({ state, target: 'demo', size: bytes.length })
	else await expect(client.send(archive)).rejects.toThrow(/failed/)
	const [intent] = await intents()
	expect(intent.state).toBe(state)
	expect(await sources()).toEqual([])
	expect(wires()).toHaveLength(1)
	expect(requests.filter(line => line === 'POST /api/uploads')).toHaveLength(1)
	expect(requests.filter(line => line === `PUT /api/uploads/${intent.id}`)).toHaveLength(3)
	expect(requests.filter(line => line === `POST /api/uploads/${intent.id}/deploy`)).toHaveLength(1)
	expect(requests).toContain(`GET /api/uploads/${intent.id}/deploy`)
	expect(requests.at(-1)).toBe(`DELETE /api/uploads/${intent.id}`)
	expect(messages.join(' ')).toContain(intent.id)
	expect(messages.join(' ')).not.toContain(token)
})

test('the token client preserves an unconfirmed source and resumes through the real receipt API without resubmission', async () => {
	const { uploader } = await import('../../ajo-kit-server/src/upload.ts')
	const { token } = await principal()
	const credential = join(root, 'credential')
	const archive = join(root, 'client.oci')
	writeFileSync(credential, token, { mode: 0o600 })
	writeFileSync(archive, value)
	let clock = Date.now()
	const requests: string[] = []
	const transport: typeof globalThis.fetch = async (input, options) => {
		const url = new URL(String(input))
		const method = options?.method ?? 'GET'
		const headers = Object.fromEntries(new Headers(options?.headers))
		const body = typeof options?.body === 'string' ? JSON.parse(options.body) : options?.body instanceof Uint8Array ? options.body : undefined
		requests.push(`${method} ${url.pathname}`)
		const response = await invoke(method, url.pathname, token, body, headers)
		return new Response(response.body === null ? null : JSON.stringify(response.body), { status: response.status })
	}
	const client = uploader('https://panel.example.com', credential, 'demo', { fetch: transport, now: () => clock, sleep: async () => { clock += 450_000 }, report: () => {} })
	await expect(client.send(archive)).rejects.toThrow(/unconfirmed/)
	const [intent] = await intents()
	expect(intent.state).toBe('submitted')
	expect(await sources()).toHaveLength(1)
	expect(requests.some(line => line.startsWith('DELETE'))).toBe(false)
	expect(wires()).toHaveLength(1)
	await success(intent.id)
	requests.length = 0
	await expect(client.resume(intent.id)).resolves.toMatchObject({ id: intent.id, state: 'succeeded' })
	expect(requests).toEqual([`GET /api/uploads/${intent.id}/deploy`, `DELETE /api/uploads/${intent.id}`])
	expect(wires()).toHaveLength(1)
	expect(await sources()).toEqual([])
})

test('the token client treats a submission digest mismatch as a definite failure', async () => {
	const { uploader } = await import('../../ajo-kit-server/src/upload.ts')
	const { token } = await principal()
	const credential = join(root, 'credential')
	const archive = join(root, 'client.oci')
	writeFileSync(credential, token, { mode: 0o600 })
	writeFileSync(archive, value)
	const requests: string[] = []
	const messages: string[] = []
	const transport: typeof globalThis.fetch = async (input, options) => {
		const url = new URL(String(input))
		const method = options?.method ?? 'GET'
		const headers = Object.fromEntries(new Headers(options?.headers))
		// Bytes altered in transit reach the spool with a valid length and a wrong digest.
		const body = typeof options?.body === 'string' ? JSON.parse(options.body) : options?.body instanceof Uint8Array ? options.body.map(byte => byte ^ 1) : undefined
		requests.push(`${method} ${url.pathname}`)
		const response = await invoke(method, url.pathname, token, body, headers)
		return new Response(response.body === null ? null : JSON.stringify(response.body), { status: response.status })
	}
	const client = uploader('https://panel.example.com', credential, 'demo', { fetch: transport, sleep: async () => {}, report: message => messages.push(message) })
	await expect(client.send(archive)).rejects.toThrow('Upload digest mismatch; nothing was submitted')
	const id = requests[1].split('/')[3]
	expect(requests).toEqual(['POST /api/uploads', `PUT /api/uploads/${id}`, `POST /api/uploads/${id}/deploy`])
	expect(messages.join(' ')).toContain(id)
	expect(await intents()).toEqual([])
	expect(await sources()).toEqual([])
	expect(wires()).toEqual([])
})
