import { randomUUID } from 'node:crypto'
import { once } from 'node:events'
import { createServer, type RequestListener, type Server, type ServerResponse } from 'node:http'
import type { AddressInfo } from 'node:net'
import { render } from 'ajo/html'
import { jsx } from 'ajo/jsx-runtime'
import type { Request, Response } from 'ajo-kit'
import { close, connect, db } from 'ajo-kit/database'
import { afterEach, beforeEach, expect, test, vi } from 'vitest'
import { up } from '../../../ajo-kit-auth/migrations/0001_initial'
import { actions as account } from '../../src/(app)/account/delete/handler'
import { actions, page } from '../../src/(app)/assistant/handler'
import Assistant from '../../src/(app)/assistant/page'
import { forget } from '../../src/data/assistant'
import { instructions } from '../../src/data/catalog'

const broadcast = vi.hoisted(() => vi.fn())
vi.mock('ajo-kit/server', () => ({ emit: broadcast }))
vi.mock('virtual:ajo/routes', () => ({ routes: {} }))
const action = { emit: vi.fn() }
const track = vi.fn()
let user = 0
let server: Server | undefined
let token: string

beforeEach(() => {
	user++
	token = randomUUID()
	vi.stubEnv('ASSISTANT_TOKEN', token)
	vi.stubEnv('ASSISTANT_URL', undefined)
	vi.clearAllMocks()
	broadcast.mockReset()
})

afterEach(async () => {
	vi.useRealTimers()
	if (server) {
		const closed = once(server, 'close')
		server.close()
		server.closeAllConnections()
		await closed
		server = undefined
	}
	vi.unstubAllEnvs()
})

async function listen(handler: RequestListener) {
	server = createServer(handler)
	server.listen(0, '127.0.0.1')
	await once(server, 'listening')
	vi.stubEnv('ASSISTANT_URL', `http://127.0.0.1:${(server.address() as AddressInfo).port}`)
}

const req = (id: number, text?: string, after?: number) => ({ user: { id }, track, body: { text, after } }) as unknown as Request
const load = (id = user) => page(req(id))
const send = (text = 'Hello', id = user, after?: number) => actions.send(req(id, text, after), {} as Response, action)
const finished = (id = user) => vi.waitFor(() => expect(load(id).pending).toBeNull())
const failed = async () => {
	await finished()
	expect(load().messages.at(-1)).toMatchObject({ role: 'assistant', parts: [], failed: true })
	expect(broadcast).toHaveBeenCalledWith(`assistant:${user}`)
}

test('deleting an account releases its history and pending reply before SQLite reuses the id', async () => {
	connect(':memory:')
	try {
		await up(db())
		const create = (email: string) => db().insertInto('users').values({ email }).returning('id').executeTakeFirstOrThrow()
		const first = await create('first@example.test')
		const closed = Promise.withResolvers<void>()
		let hold = false
		let messages: unknown
		await listen(async (req, res) => {
			let body = ''
			for await (const chunk of req) body += chunk
			messages = JSON.parse(body).messages
			if (hold) {
				res.on('close', closed.resolve)
				res.write('{"text":"partial"}\n')
			} else res.end('{"text":"reply"}\n{"done":true}\n')
		})
		await send('First turn', first.id)
		await vi.waitFor(() => expect(load(first.id).messages).toHaveLength(2))
		hold = true
		await send('Second turn', first.id)
		await vi.waitFor(() => expect(load(first.id).pending).toEqual([{ text: 'partial' }]))

		const deleteRequest = { ...req(first.id), body: { confirmation: 'DELETE' } }
		await account.default(deleteRequest, { setHeader: vi.fn() } as unknown as Response, action)
		const next = await create('next@example.test')
		expect(next.id).toBe(first.id)
		expect(load(next.id)).toMatchObject({ messages: [], pending: null })
		await closed.promise
		hold = false
		await send('Fresh start', next.id)
		await vi.waitFor(() => expect(load(next.id).messages).toHaveLength(2))
		expect(messages).toEqual([{ role: 'user', text: 'Fresh start' }])
	} finally {
		await close()
	}
})

test('configuration and validated text are required before opening a conversation', async () => {
	expect(load()).toEqual({ available: false, messages: [], pending: null })
	await expect(send()).rejects.toMatchObject({ status: 503 })
	vi.stubEnv('ASSISTANT_URL', 'http://127.0.0.1')
	for (const text of ['   ', 'a'.repeat(4001)]) await expect(send(text)).rejects.toMatchObject({ status: 400 })
	vi.stubEnv('ASSISTANT_TOKEN', undefined)
	expect(load().available).toBe(false)
	await expect(send()).rejects.toMatchObject({ status: 503 })
	expect(action.emit).not.toHaveBeenCalled()
})

function mockAgent() {
	vi.stubEnv('ASSISTANT_URL', 'http://127.0.0.1')
	return vi.spyOn(globalThis, 'fetch').mockImplementation(async () => new globalThis.Response('{"done":true}\n'))
}

async function stale(id: number, after: number) {
	const before = load(id)
	const calls = vi.mocked(fetch).mock.calls.length
	await expect(send('Book', id, after)).rejects.toMatchObject({ status: 409, message: 'This form was already answered.' })
	expect(load(id)).toEqual(before)
	expect(fetch).toHaveBeenCalledTimes(calls)
}

test('a form can only answer the last message in its own conversation once', async () => {
	const agent = mockAgent()
	const question = 'x'.repeat(4000)
	await send(' ' + question + ' ')
	await finished()
	const [first, reply] = load().messages
	expect(reply.id).toBe(first.id + 1)
	await stale(user + 1000, reply.id)
	await stale(user, first.id)
	await expect(send('Book', user, 1.5)).rejects.toMatchObject({ status: 400 })
	await send('Book', user, reply.id)
	await finished()
	expect(load().messages.map(m => m.parts)).toEqual([[{ text: question }], [], [{ text: 'Book' }], []])
	expect(agent).toHaveBeenCalledTimes(2)
	await stale(user, reply.id)
})

test.each(['forget', 'eviction'])('a form from a lost conversation is rejected after %s', async loss => {
	const agent = mockAgent()
	await send()
	await finished()
	const previous = load().messages
	expect(previous).toHaveLength(2)
	const after = previous[1].id

	if (loss === 'forget') forget(user)
	else {
		const others = Array.from({ length: 32 }, (_, i) => 3000 + i)
		try {
			for (const other of others) {
				await send('Hello', other)
				await finished(other)
			}
		} finally {
			for (const other of others) forget(other)
		}
	}
	expect(load().messages).toEqual([])
	await send()
	await finished()
	const current = load().messages
	expect(current).toHaveLength(2)
	await stale(user, after)
	const calls = agent.mock.calls.length
	await send('Book', user, current[1].id)
	await finished()
	expect(agent).toHaveBeenCalledTimes(calls + 1)
})

test('live snapshots coalesce deltas, commit the reply and carry both roles into the next request', async () => {
	const requests: { body: string; auth?: string; method?: string }[] = []
	const responses: ServerResponse[] = []
	await listen(async (req, res) => {
		let body = ''
		for await (const chunk of req) body += chunk
		requests.push({ body, auth: req.headers.authorization, method: req.method })
		res.writeHead(200, { 'Content-Type': 'application/x-ndjson' })
		res.flushHeaders()
		responses.push(res)
	})
	const question = 'Hello'
	await send('  Hello  ')
	const key = `assistant:${user}`
	expect(action.emit).toHaveBeenCalledWith(key)
	expect(load()).toMatchObject({ available: true, pending: [], messages: [{ parts: [{ text: question }] }] })
	expect(track).toHaveBeenCalledWith(key)
	expect(load(user + 1000).messages).toEqual([])
	const first = load().messages[0].id
	await expect(send('again', user, first - 1)).rejects.toMatchObject({ status: 409, message: 'Wait for the current reply to finish.' })
	await vi.waitFor(() => expect(responses).toHaveLength(1))
	expect(requests[0].method).toBe('POST')
	expect(requests[0].auth === `Bearer ${token}`).toBe(true)
	const body = JSON.parse(requests[0].body)
	expect(body).toEqual({ system: expect.stringContaining(instructions), messages: [{ role: 'user', text: question }] })
	expect(body.system).toContain('Answer the last user message.')

	responses[0].write('{"text":"Hel"}\n')
	await vi.waitFor(() => expect(broadcast).toHaveBeenCalledTimes(1))
	expect(load().pending).toEqual([{ text: 'Hel' }])
	responses[0].write('{"text":"l"}\n{"text":"o"}\n')
	await vi.waitFor(() => expect(broadcast).toHaveBeenCalledTimes(2))
	expect(load().pending).toEqual([{ text: 'Hello' }])
	const root = { id: 'plans', type: 'Card', title: 'Plans', children: ['table'] }
	const table = { id: 'table', type: 'Table', columns: ['Price'], rows: [['$10']] }
	const row = JSON.stringify(table)
	const chunks = ['!\n``', '`ui\n' + JSON.stringify(root) + '\n' + row.slice(0, 6), row.slice(6) + '\n```\nGoodbye']
	const write = (text: string) => responses[0].write(JSON.stringify({ text }) + '\n')
	write(chunks[0])
	await vi.waitFor(() => expect(broadcast).toHaveBeenCalledTimes(3))
	expect(load().pending).toEqual([{ text: 'Hello!' }])
	write(chunks[1])
	await vi.waitFor(() => expect(broadcast).toHaveBeenCalledTimes(4))
	expect(load().pending).toEqual([{ text: 'Hello!' }, { ui: [root] }])
	write(chunks[2])
	responses[0].end('{"done":true}\n')
	await finished()
	expect(load().messages).toEqual([
		{ id: first, role: 'user', parts: [{ text: question }] },
		{ id: first + 1, role: 'assistant', parts: [{ text: 'Hello!' }, { ui: [root, table] }, { text: 'Goodbye' }] },
	])
	expect(broadcast.mock.calls).toEqual([[key], [key], [key], [key], [key]])

	await send('More')
	await vi.waitFor(() => expect(responses).toHaveLength(2))
	expect(JSON.parse(requests[1].body).messages).toEqual([
		{ role: 'user', text: question }, { role: 'assistant', text: 'Hello' + chunks.join('') }, { role: 'user', text: 'More' },
	])
	responses[1].end('{"done":true}\n')
	await finished()
})

test('the server logs a count and the first block error only at completion', async () => {
	const log = vi.spyOn(console, 'error').mockImplementation(() => {})
	const held = Promise.withResolvers<ServerResponse>()
	const root = { id: 'r', type: 'Card', title: 'Visible' }
	const raw = ['```ui', JSON.stringify(root), '', 'private model output', 'skipped', '```',
		'Still here', '```ui', '{"type":"Card","id":"r","private property":0}', '```'].join('\n')
	await listen((_req, res) => {
		res.write(JSON.stringify({ text: raw + '\n' }) + '\n')
		held.resolve(res)
	})
	// Fences in user messages are literal text.
	await send(raw)
	const first = load().messages[0].id
	const parts = [{ ui: [root], failed: true }, { text: 'Still here' }, { ui: [], failed: true }]
	await vi.waitFor(() => expect(load().pending).toEqual(parts))
	expect(log).not.toHaveBeenCalled()
	const response = await held.promise
	response.end('{"done":true}\n')
	await finished()
	expect(load().messages).toEqual([
		{ id: first, role: 'user', parts: [{ text: raw }] },
		{ id: first + 1, role: 'assistant', parts },
	])
	expect(log.mock.calls).toEqual([
		['[ajo] [error] Assistant UI blocks failed: 2. First error on line 3: invalid JSON'],
	])
})

test.each([
	['non-200 success status', 201, '{"done":true}\n'],
	['HTTP unavailable', 503, ''],
	['invalid JSON', 200, '{\n'],
	['invalid shape', 200, '{"text":123}\n'],
	['ambiguous shape', 200, '{"text":"bad","done":true}\n'],
	['explicit failure', 200, '{"error":"private upstream detail"}\n'],
	['missing terminator', 200, '{"text":"partial"}\n'],
] as const)('%s leaves a failed message and logs the detail on the server', async (_, status, body) => {
	const log = vi.spyOn(console, 'error').mockImplementation(() => {})
	await listen((_req, res) => res.writeHead(status).end(body))
	await send()
	await failed()
	expect(log).toHaveBeenCalledWith(expect.any(String), expect.any(Error))
	if (body.includes('private upstream detail')) {
		expect(log.mock.calls[0][1].message).toBe('private upstream detail')
		expect(JSON.stringify(load())).not.toContain('private upstream detail')
	}
})

test('a network failure releases the conversation', async () => {
	vi.spyOn(console, 'error').mockImplementation(() => {})
	await listen(req => req.socket.destroy())
	await send()
	await failed()
})

test.each(['\ninvalid', ' '])('malformed credentials (%j) leave a failed reply with a safe diagnostic', async suffix => {
	const log = vi.spyOn(console, 'error').mockImplementation(() => {})
	vi.stubEnv('ASSISTANT_TOKEN', token + suffix)
	vi.stubEnv('ASSISTANT_URL', 'http://127.0.0.1')
	await send()
	await failed()
	expect(log.mock.calls.some(args => args.some(arg => String(arg).includes(token)))).toBe(false)
	expect(log.mock.calls.some(args => args.some(arg => String(arg).includes('ASSISTANT_TOKEN')))).toBe(true)
	expect(JSON.stringify(load()).includes(token)).toBe(false)
})

test('credentials echoed in an upstream diagnostic stay out of the log', async () => {
	const log = vi.spyOn(console, 'error').mockImplementation(() => {})
	await listen((_req, res) => res.end(JSON.stringify({ error: `Rejected Bearer ${token}` }) + '\n'))
	await send()
	await failed()
	expect(log.mock.calls.some(args => args.some(arg => String(arg).includes(token)))).toBe(false)
	expect(log.mock.calls.some(args => args.some(arg => String(arg).includes('Rejected Bearer [redacted]')))).toBe(true)
})

test('malformed UTF-8 fails even when the peer sends done', async () => {
	vi.spyOn(console, 'error').mockImplementation(() => {})
	await listen((_req, res) => {
		res.write('{"text":"')
		res.write(Buffer.from([0xff]))
		res.end('"}\n{"done":true}\n')
	})
	await send()
	await failed()
})

test('the total deadline cancels an unfinished reply and closes its socket', async () => {
	vi.spyOn(console, 'error').mockImplementation(() => {})
	const closed = Promise.withResolvers<void>()
	const started = Promise.withResolvers<ServerResponse>()
	await listen((_req, res) => {
		res.on('close', closed.resolve)
		res.write('{"text":"started"}\n')
		started.resolve(res)
	})
	vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
	await send()
	await vi.waitFor(() => expect(load().pending).toEqual([{ text: 'started' }]))
	await vi.advanceTimersByTimeAsync(118_000)
	const res = await started.promise
	res.write('{"text":" again"}\n')
	await vi.waitFor(() => expect(load().pending).toEqual([{ text: 'started again' }]))
	await vi.advanceTimersByTimeAsync(2000)
	vi.useRealTimers()
	await closed.promise
	await failed()
})

test('accepts 32000 characters and cancels the socket as soon as another arrives', async () => {
	vi.spyOn(console, 'error').mockImplementation(() => {})
	const closed = Promise.withResolvers<void>()
	const text = 'a'.repeat(32_000)
	let overflow = false
	await listen((_req, res) => {
		res.write(JSON.stringify({ text }) + '\n')
		if (overflow) {
			res.on('close', closed.resolve)
			res.write('{"text":"!"}\n')
		} else res.end('{"done":true}\n')
	})
	await send()
	await finished()
	expect(load().messages.at(-1)?.parts).toEqual([{ text }])
	overflow = true
	await send()
	await closed.promise
	await failed()
})

test('retains 40 messages and fits the newest complete history inside 256 KiB of JSON', async () => {
	const text = '"\n🌊'.repeat(8000)
	const question = (i: number) => 'x'.repeat(1400) + i
	let received = ''
	await listen(async (req, res) => {
		const chunks: Buffer[] = []
		for await (const chunk of req) chunks.push(chunk)
		received = Buffer.concat(chunks).toString()
		res.end(JSON.stringify({ text }) + '\n{"done":true}\n')
	})
	for (let i = 0; i < 21; i++) {
		const completed = Promise.withResolvers<void>()
		broadcast.mockImplementation(() => { if (load().pending === null) completed.resolve() })
		await send(question(i))
		await completed.promise
	}
	const messages = load().messages
	expect(messages).toHaveLength(40)
	expect(messages[0]).toMatchObject({ role: 'user', parts: [{ text: question(1) }] })
	const { messages: sent, system } = JSON.parse(received)
	const history = messages.slice(0, -1).map(({ role, parts }) => {
		if (parts.length !== 1 || !('text' in parts[0])) throw new Error('Expected a single text part')
		return { role, text: parts[0].text }
	})
	expect(sent).toEqual(history.slice(-sent.length))
	expect(Buffer.byteLength(received)).toBeLessThanOrEqual(256 * 1024)
	const extra = history.slice(-sent.length - 1)
	expect(Buffer.byteLength(JSON.stringify({ messages: extra }))).toBeLessThanOrEqual(256 * 1024)
	expect(Buffer.byteLength(JSON.stringify({ system, messages: extra }))).toBeGreaterThan(256 * 1024)
})

test('bounds the number of conversations while keeping an in-flight reply', async () => {
	const held = Promise.withResolvers<ServerResponse>()
	let first = true
	await listen((_req, res) => {
		if (first) {
			first = false
			held.resolve(res)
		} else res.end('{"done":true}\n')
	})
	await send()
	const res = await held.promise
	for (let i = 1; i <= 32; i++) {
		const id = 2000 + i
		const completed = Promise.withResolvers<void>()
		broadcast.mockImplementation(key => { if (key === `assistant:${id}` && load(id).pending === null) completed.resolve() })
		await send('Hello', id)
		await completed.promise
	}
	expect(load(2001).messages).toEqual([])
	expect(load(2002).messages).toHaveLength(2)
	expect(load().pending).toEqual([])
	res.end('{"done":true}\n')
	await finished()
})

test('the page escapes model text, shows a generic failure and disables the pending composer', () => {
	const data = {
		available: true,
		messages: [{ id: 1, role: 'assistant', failed: true, parts: [{ text: 'private upstream detail' }] }],
		pending: [{ text: '<b>still writing</b>' }],
	}
	const html = render(jsx(Assistant, { data, params: {}, loading: false }))
	expect(html).toContain('&#60;b&#62;still writing&#60;/b&#62;')
	expect(html).toContain('The reply failed.')
	expect(html).not.toContain('private upstream detail')
	expect(html).toMatch(/<input\b[^>]* disabled/)
	expect(html).toMatch(/<button\b[^>]*type="submit"[^>]* disabled/)
})
