import { createHash, randomUUID } from 'node:crypto'
import { chmodSync, mkdtempSync, rmSync, symlinkSync, truncateSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { originOf, uploader, type Receipt } from '../src/upload.ts'

const id = 'ab'.repeat(16)
const secret = randomUUID()
const target = 'staging.demo'
const chunkSize = 524288
const created = 1700000000001
let root: string
let token: string
let archive: string

beforeEach(() => {
	root = mkdtempSync(join(tmpdir(), 'ajo-token-test-'))
	token = join(root, 'token')
	archive = join(root, 'artifact.oci')
	writeFileSync(token, secret + '\n', { mode: 0o600 })
	writeFileSync(archive, Buffer.from([0, 255, 128, 10, 5]))
})
afterEach(() => {
	vi.useRealTimers()
	vi.restoreAllMocks()
	vi.unstubAllGlobals()
	rmSync(root, { recursive: true, force: true })
})

type Call = { method: string; path: string; init: RequestInit }
function fixture(intercept?: (call: Call, respond: () => Response) => Response | Promise<Response>) {
	const calls: Call[] = []
	const chunks: { offset: number; bytes: Buffer }[] = []
	const reports: string[] = []
	let clock = created
	let tuple = { target, size: 5, sha256: createHash('sha256').update(Buffer.from([0, 255, 128, 10, 5])).digest('hex') }
	let offset = 0
	let terminal: Receipt['state'] = 'succeeded'
	const metadata = () => ({ id, ...tuple, offset, state: 'receiving', created, expiry: created + 900000, limits: { chunk: chunkSize, size: 134217728, account: 1, total: 4, lifetime: 900000, reserve: 67108864 } })
	const receipt = (): Receipt => ({
		id, ...tuple, created, deadline: Math.floor(created / 1000) + 120, state: terminal,
		detail: terminal === 'failed' ? 'previous_restored' : terminal === 'submitted' ? 'awaiting_host' : 'ready',
		version: terminal === 'submitted' ? '' : 'v1700000000', finished: terminal === 'submitted' || terminal === 'running' ? 0 : 1700000001000,
	})
	const fetch = vi.fn<typeof globalThis.fetch>(async (input, init = {}) => {
		const call = { method: init.method ?? 'GET', path: new URL(String(input)).pathname, init }
		calls.push(call)
		const respond = () => {
			if (call.method === 'POST' && call.path === '/api/uploads') {
				tuple = JSON.parse(String(init.body))
				return Response.json(metadata(), { status: 201 })
			}
			if (call.method === 'PUT') {
				const bytes = Buffer.from(init.body as Uint8Array)
				const position = Number(new Headers(init.headers).get('upload-offset'))
				chunks.push({ offset: position, bytes })
				offset = position + bytes.length
				return Response.json(metadata())
			}
			if (call.path.endsWith('/deploy')) return Response.json(receipt(), { status: call.method === 'POST' && terminal === 'submitted' ? 202 : 200 })
			if (call.method === 'DELETE') return new Response(null, { status: 204 })
			throw new Error('Unexpected fixture request')
		}
		return intercept ? intercept(call, respond) : respond()
	})
	return {
		calls, chunks, reports, fetch, metadata, receipt,
		setState(value: Receipt['state']) { terminal = value },
		advance(ms: number) { clock += ms },
		client: () => uploader('https://panel.example.com', token, target, { fetch, now: () => clock, sleep: async ms => { clock += ms }, report: message => reports.push(message) }),
	}
}

describe('origin and credentials', () => {
	it.each(['http://panel.test', 'https://user:password@panel.test', 'https://@panel.test', 'https://panel.test/a', 'https://panel.test/..',
		'https://panel.test/a/..', 'https://panel.test/%2e%2e', 'https://panel.test?', 'https://panel.test#', 'https://panel.test?x=1',
		'https://panel.test/#fragment', ' https://panel.test', 'https://panel.test\n', 'https://panel.test\\'])('rejects non-origin input %j', value => {
		expect(() => originOf(value)).toThrow(/HTTPS origin/)
	})
	it('accepts HTTPS origins and explicit TLS ports', () => {
		expect(originOf('https://Panel.example.com/')).toBe('https://panel.example.com')
		expect(originOf('https://localhost:9443')).toBe('https://localhost:9443')
	})
	it('rejects missing, oversized, multiline and symlink credentials with synthetic errors', () => {
		expect(() => uploader('https://panel.test', join(root, secret), target)).toThrow(/token file/)
		writeFileSync(token, 'a'.repeat(4097))
		expect(() => fixture().client()).toThrow(/4096/)
		writeFileSync(token, secret + '\nother-token')
		expect(() => fixture().client()).toThrow(/one plaintext/)
		const link = join(root, 'token-link')
		if (process.platform !== 'win32') {
			symlinkSync(token, link)
			expect(() => uploader('https://panel.test', link, target)).toThrow(/regular file/)
		}
	})
	it.runIf(process.platform !== 'win32')('requires private POSIX token permissions', () => {
		chmodSync(token, 0o644)
		expect(() => fixture().client()).toThrow(/private/)
	})
	it('keeps TLS failures synthetic and never retries creation', async () => {
		const server = fixture(() => { throw new Error('TLS error including ' + secret) })
		await expect(server.client().send(archive)).rejects.toThrow(/reservation was not confirmed/)
		expect(server.calls).toHaveLength(1)
		expect(server.calls[0].init.redirect).toBe('error')
		expect(Object.keys(server.calls[0].init).sort()).toEqual(['body', 'headers', 'method', 'redirect', 'signal'])
		expect(server.reports.join(' ')).not.toContain(secret)
	})
	it('rejects a redirect without following or creating another reservation', async () => {
		const server = fixture(() => new Response(null, { status: 307, headers: { location: 'https://other.test/' } }))
		await expect(server.client().send(archive)).rejects.toThrow(/not confirmed/)
		expect(server.calls).toHaveLength(1)
	})
})

describe('bounded upload', () => {
	it('hashes the whole binary archive and sends exact bounded offsets and final bytes', async () => {
		const bytes = Buffer.alloc(chunkSize * 2 + 19)
		for (let index = 0; index < bytes.length; index++) bytes[index] = index % 251
		writeFileSync(archive, bytes)
		const server = fixture()
		const result = await server.client().send(archive)
		expect(result.sha256).toBe(createHash('sha256').update(bytes).digest('hex'))
		expect(server.chunks.map(chunk => [chunk.offset, chunk.bytes.length])).toEqual([[0, chunkSize], [chunkSize, chunkSize], [chunkSize * 2, 19]])
		expect(Buffer.concat(server.chunks.map(chunk => chunk.bytes))).toEqual(bytes)
		expect(server.calls.map(call => [call.method, call.path])).toEqual([
			['POST', '/api/uploads'], ['PUT', '/api/uploads/' + id], ['PUT', '/api/uploads/' + id], ['PUT', '/api/uploads/' + id],
			['POST', '/api/uploads/' + id + '/deploy'], ['DELETE', '/api/uploads/' + id],
		])
		expect(server.reports[0]).toContain(id)
	})
	it.each([0, 134217729])('rejects archive size %i before requesting a reservation', async size => {
		truncateSync(archive, size)
		const server = fixture()
		await expect(server.client().send(archive)).rejects.toThrow(/128 MiB/)
		expect(server.calls).toHaveLength(0)
	})
	it('repeats only the same committed chunk after a lost PUT reply', async () => {
		let lost = false
		const server = fixture((call, respond) => {
			const response = respond()
			if (call.method === 'PUT' && !lost) { lost = true; throw new Error(secret) }
			return response
		})
		await server.client().send(archive)
		expect(server.chunks).toHaveLength(2)
		expect(server.chunks[0]).toEqual(server.chunks[1])
		expect(server.calls.filter(call => call.path === '/api/uploads')).toHaveLength(1)
	})
	it.each([408, 409, 429, 500, 503])('limits HTTP %i chunk retries to three and cleans only the source', async status => {
		const server = fixture((call, respond) => call.method === 'PUT' ? new Response(secret, { status }) : respond())
		await expect(server.client().send(archive)).rejects.toThrow('HTTP ' + status)
		expect(server.calls.filter(call => call.method === 'PUT')).toHaveLength(3)
		expect(server.calls.filter(call => call.path.endsWith('/deploy'))).toHaveLength(0)
		expect(server.calls.at(-1)?.method).toBe('DELETE')
	})
	it('keeps the upload failure when cleanup finds the known source already absent', async () => {
		const server = fixture((call, respond) => {
			if (call.method === 'PUT') return new Response(secret, { status: 400 })
			if (call.method === 'DELETE') return new Response(null, { status: 404 })
			return respond()
		})
		await expect(server.client().send(archive)).rejects.toThrow('HTTP 400')
		expect(server.calls.map(call => [call.method, call.path])).toEqual([
			['POST', '/api/uploads'], ['PUT', '/api/uploads/' + id], ['DELETE', '/api/uploads/' + id],
		])
		expect(server.reports).toEqual([])
	})
	it('rejects an offset mismatch without another chunk or any intent', async () => {
		const server = fixture((call, respond) => {
			if (call.method !== 'PUT') return respond()
			respond()
			return Response.json({ ...server.metadata(), offset: 0 })
		})
		await expect(server.client().send(archive)).rejects.toThrow(/invalid/)
		expect(server.calls.filter(call => call.method === 'PUT')).toHaveLength(1)
		expect(server.calls.some(call => call.path.endsWith('/deploy'))).toBe(false)
		expect(server.calls.at(-1)?.method).toBe('DELETE')
	})
	it.each([401, 403, 429])('reports a concrete creation refusal HTTP %i without retrying or reading its body', async status => {
		const server = fixture(() => new Response(secret, { status }))
		await expect(server.client().send(archive)).rejects.toThrow('HTTP ' + status)
		expect(server.calls).toHaveLength(1)
		expect(server.reports.join(' ')).not.toContain(secret)
	})
	it('never retries creation when its reply is lost after the server reserved space', async () => {
		const server = fixture((call, respond) => {
			const response = respond()
			if (call.path === '/api/uploads') throw new Error(secret)
			return response
		})
		await expect(server.client().send(archive)).rejects.toThrow(/creation was not retried/)
		expect(server.calls.map(call => call.method)).toEqual(['POST'])
	})
	it('rejects negotiated chunk bounds before PUT or deployment', async () => {
		const server = fixture((call, respond) => {
			if (call.path !== '/api/uploads') return respond()
			respond()
			return Response.json({ ...server.metadata(), limits: { ...server.metadata().limits, chunk: chunkSize + 1 } }, { status: 201 })
		})
		await expect(server.client().send(archive)).rejects.toThrow(/invalid/)
		expect(server.calls).toHaveLength(1)
	})
})

describe('deployment observation', () => {
	it.each(['lost', '503'])('observes with GET after %s submission and never submits again', async fault => {
		const server = fixture((call, respond) => {
			if (call.method === 'POST' && call.path.endsWith('/deploy')) {
				expect(server.reports.join(' ')).toContain(id)
				if (fault === 'lost') throw new Error(secret)
				return new Response(secret, { status: 503 })
			}
			return respond()
		})
		await expect(server.client().send(archive)).resolves.toMatchObject({ state: 'succeeded' })
		expect(server.calls.filter(call => call.path.endsWith('/deploy')).map(call => call.method)).toEqual(['POST', 'GET'])
	})
	it('reports a submission digest mismatch as a definite failure without observing or cleaning up', async () => {
		const server = fixture((call, respond) => call.method === 'POST' && call.path.endsWith('/deploy') ? new Response(secret, { status: 422 }) : respond())
		await expect(server.client().send(archive)).rejects.toThrow('Upload digest mismatch; nothing was submitted')
		expect(server.calls.map(call => call.method).slice(-2)).toEqual(['PUT', 'POST'])
		expect(server.reports.join(' ')).toContain(id)
		expect(server.reports.join(' ')).not.toContain(secret)
	})
	it.each([[202, 'succeeded'], [200, 'submitted']] as const)('rejects submit status %i inconsistent with state %s', async (status, state) => {
		const server = fixture((call, respond) => call.method === 'POST' && call.path.endsWith('/deploy') ? Response.json(server.receipt(), { status }) : respond())
		server.setState(state)
		await expect(server.client().send(archive)).rejects.toThrow(/unconfirmed/)
		expect(server.calls.filter(call => call.path.endsWith('/deploy')).map(call => call.method)).toEqual(['POST'])
		expect(server.calls.some(call => call.method === 'DELETE')).toBe(false)
	})
	it.each(['failed', 'refused', 'interrupted'] as const)('reports %s as failure even when cleanup fails', async state => {
		const server = fixture((call, respond) => call.method === 'DELETE' ? new Response(secret, { status: 500 }) : respond())
		server.setState(state)
		await expect(server.client().send(archive)).rejects.toThrow('Deployment ' + state)
		expect(server.reports.join(' ')).toContain('cleanup was not confirmed')
		expect(server.reports.join(' ')).not.toContain(secret)
	})
	it.each(['POST', 'GET'])('preserves the source on authorization failure during %s handoff observation', async method => {
		const server = fixture((call, respond) => {
			if (!call.path.endsWith('/deploy')) return respond()
			return new Response(secret, { status: call.method === method ? 403 : 503 })
		})
		await expect(server.client().send(archive)).rejects.toThrow(/unconfirmed/)
		expect(server.calls.filter(call => call.method === 'POST' && call.path.endsWith('/deploy'))).toHaveLength(1)
		expect(server.calls.some(call => call.method === 'DELETE')).toBe(false)
	})
	it('preserves verified success when reservation cleanup fails', async () => {
		const server = fixture((call, respond) => call.method === 'DELETE' ? new Response(secret, { status: 500 }) : respond())
		await expect(server.client().send(archive)).resolves.toMatchObject({ state: 'succeeded' })
		expect(server.reports.join(' ')).toContain('cleanup was not confirmed')
		expect(server.reports.join(' ')).not.toContain(secret)
	})
	it.each(['succeeded', 'failed'] as const)('resumes a %s receipt repeatedly after its upload was removed without a cleanup warning', async state => {
		let removed = false
		const server = fixture((call, respond) => {
			if (call.method !== 'DELETE') return respond()
			const status = removed ? 404 : 204
			removed = true
			return new Response(null, { status })
		})
		server.setState(state)
		for (let attempt = 0; attempt < 2; attempt++) {
			const result = server.client().resume(id)
			if (state === 'failed') await expect(result).rejects.toThrow('Deployment failed; previous App restored; recovery ID ' + id)
			else await expect(result).resolves.toEqual(server.receipt())
		}
		expect(server.calls.map(call => [call.method, call.path])).toEqual([
			['GET', '/api/uploads/' + id + '/deploy'], ['DELETE', '/api/uploads/' + id],
			['GET', '/api/uploads/' + id + '/deploy'], ['DELETE', '/api/uploads/' + id],
		])
		expect(server.reports).toEqual(['Observing deployment ID ' + id, 'Observing deployment ID ' + id])
	})
	it.each([401, 403, 500, 503, 'network'] as const)('still warns on %s cleanup failure after resuming a failed deployment', async fault => {
		const server = fixture((call, respond) => {
			if (call.method !== 'DELETE') return respond()
			if (fault === 'network') throw new Error(secret)
			return new Response(secret, { status: fault })
		})
		server.setState('failed')
		await expect(server.client().resume(id)).rejects.toThrow('Deployment failed; previous App restored; recovery ID ' + id)
		expect(server.calls.map(call => call.method)).toEqual(['GET', 'DELETE'])
		expect(server.reports).toContain('Upload cleanup was not confirmed; upload ID ' + id)
		expect(server.reports.join(' ')).not.toContain(secret)
	})
	it('times out pending observation without deleting the source; resume only observes', async () => {
		const server = fixture((call, respond) => {
			if (call.path.endsWith('/deploy')) server.advance(300001)
			return respond()
		})
		server.setState('submitted')
		await expect(server.client().resume(id)).rejects.toThrow('--resume ' + id)
		expect(server.calls.every(call => call.method === 'GET')).toBe(true)
		expect(server.calls.length).toBeLessThanOrEqual(4)
		server.setState('succeeded')
		const before = server.calls.length
		await server.client().resume(id)
		expect(server.calls.slice(before).map(call => call.method)).toEqual(['GET', 'DELETE'])
	})
	it.each([
		{ id: 'cd'.repeat(16) }, { target: 'other.demo' }, { size: 0 }, { sha256: 'not-a-digest' },
		{ state: ['running'], finished: 1700000001000 }, { deadline: 1 }, { finished: 1 }, { state: 'unknown' },
	])('rejects an invalid observed receipt %j without source cleanup', async changes => {
		const server = fixture((call, respond) => call.path.endsWith('/deploy') ? Response.json({ ...server.receipt(), ...changes }) : respond())
		await expect(server.client().resume(id)).rejects.toThrow(/unconfirmed/)
		expect(server.calls.map(call => call.method)).toEqual(['GET'])
	})
	it('rejects tuple drift across polls and retains the source', async () => {
		let reads = 0
		const server = fixture(() => {
			reads++
			return Response.json({ ...server.receipt(), ...(reads > 1 && { sha256: '0'.repeat(64) }) })
		})
		server.setState('submitted')
		await expect(server.client().resume(id)).rejects.toThrow(/unconfirmed/)
		expect(server.calls.map(call => call.method)).toEqual(['GET', 'GET'])
	})
})

describe('response and time bounds', () => {
	it.each(['declared', 'streamed'])('rejects an oversized %s JSON response without repeating creation', async kind => {
		const server = fixture(() => new Response(' '.repeat(8193), { headers: kind === 'declared' ? { 'content-length': '8193' } : {} }))
		await expect(server.client().send(archive)).rejects.toThrow(/not confirmed/)
		expect(server.calls).toHaveLength(1)
	})
	it('bounds a request whose fetch never settles', async () => {
		vi.useFakeTimers()
		const server = fixture(() => new Promise<Response>(() => {}))
		const rejected = expect(server.client().send(archive)).rejects.toThrow(/not confirmed/)
		await vi.advanceTimersByTimeAsync(30000)
		await rejected
		expect(server.calls[0].init.signal?.aborted).toBe(true)
		expect(server.calls).toHaveLength(1)
	})
	it('bounds a response that stops mid-body', async () => {
		vi.useFakeTimers()
		let stream: ReadableStreamDefaultController<Uint8Array>
		const body = new ReadableStream<Uint8Array>({ start(controller) { stream = controller; controller.enqueue(new TextEncoder().encode('{"id":')) } })
		const server = fixture(() => new Response(body))
		const rejected = expect(server.client().send(archive)).rejects.toThrow(/not confirmed/)
		await vi.advanceTimersByTimeAsync(30000)
		await rejected
		expect(server.calls[0].init.signal?.aborted).toBe(true)
		stream!.close()
	})
})
