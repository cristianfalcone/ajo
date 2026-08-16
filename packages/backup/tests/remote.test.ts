import { createHash } from 'node:crypto'
import { describe, expect, it } from 'vitest'
import { CHUNK_BYTES, DRIVE_SCOPE } from '../runtime/drive.js'
import { createRemote, ReauthorizationRequired } from '../runtime/remote.js'

type Scripted = {
	match?: (call: { url: string, method: string, headers: Record<string, string>, body?: string | Uint8Array }) => void
	status: number
	headers?: Record<string, string>
	body?: string | Uint8Array
	reject?: string
}

const harness = (script: Scripted[], testOrigin = 'http://127.0.0.1:9') => {
	const calls: Array<{ url: string, method: string }> = []
	const slept: number[] = []
	let clock = 0
	const remote = createRemote({
		request: async (call: { url: string, method: string, headers: Record<string, string>, body?: string | Uint8Array }) => {
			calls.push({ url: call.url, method: call.method })
			const step = script.shift()
			if (!step) throw new Error(`unscripted request: ${call.method} ${call.url}`)
			step.match?.(call)
			if (step.reject) throw new Error(step.reject)
			const headers = Object.fromEntries(
				Object.entries(step.headers ?? {}).map(([key, value]) => [key.toLowerCase(), value]))
			const payload = step.body ?? ''
			return {
				status: step.status,
				header: (name: string) => headers[name.toLowerCase()],
				body: async () => typeof payload === 'string'
					? new TextEncoder().encode(payload)
					: payload,
			}
		},
		now: () => clock,
		sleep: async (ms: number) => { slept.push(ms); clock += ms },
		random: () => 0.5,
		testOrigin,
	})
	return { remote, calls, slept, script }
}

const digest = () => {
	const hash = createHash('sha256')
	return {
		update: (bytes: Uint8Array) => { hash.update(bytes) },
		hex: () => hash.digest('hex'),
	}
}

const sha256 = (bytes: Uint8Array) => createHash('sha256').update(bytes).digest('hex')

const grant = JSON.stringify({
	access_token: 'access-test-only',
	refresh_token: 'refresh-test-only',
	token_type: 'Bearer',
	scope: DRIVE_SCOPE,
	expires_in: 3599,
})

describe('authorize', () => {
	it('walks pending, slow_down, then commits the grant', async () => {
		const { remote, slept } = harness([
			{
				status: 200,
				match: call => {
					expect(call.url).toBe('http://127.0.0.1:9/device/code')
					expect(call.body).toContain('scope=')
				},
				body: JSON.stringify({
					device_code: 'device-test-only',
					user_code: 'ABCD-EFGH',
					verification_url: 'https://www.google.com/device',
					expires_in: 600,
					interval: 5,
				}),
			},
			{ status: 428, body: '' },
			{ status: 403, body: '{"error":"slow_down"}' },
			{ status: 200, body: grant },
		])
		const codes: string[] = []
		const result = await remote.authorize({
			clientId: 'client-test-only',
			clientSecret: 'secret-test-only',
			onCode: details => { codes.push(details.userCode) },
		})
		expect(result.action).toBe('authorized')
		expect(result.refreshToken).toBe('refresh-test-only')
		expect(codes).toEqual(['ABCD-EFGH'])
		expect(slept).toEqual([5000, 5000, 10000])
	})

	it('surfaces owner denial as terminal', async () => {
		const { remote } = harness([
			{
				status: 200,
				body: JSON.stringify({
					device_code: 'device-test-only',
					user_code: 'ABCD-EFGH',
					verification_url: 'https://www.google.com/device',
					expires_in: 600,
					interval: 1,
				}),
			},
			{ status: 403, body: '{"error":"access_denied"}' },
		])
		await expect(remote.authorize({
			clientId: 'client-test-only',
			clientSecret: 'secret-test-only',
			onCode: () => {},
		})).rejects.toThrow('denied the authorization')
	})
})

describe('refresh and fingerprint', () => {
	it('retries a transport failure then refreshes', async () => {
		const { remote } = harness([
			{ status: 503, body: '' },
			{ status: 200, body: JSON.stringify({ access_token: 'access-test-only', token_type: 'Bearer', expires_in: 100 }) },
		])
		const result = await remote.refresh({
			clientId: 'client-test-only',
			clientSecret: 'secret-test-only',
			refreshToken: 'refresh-test-only',
		})
		expect(result).toEqual({ action: 'refreshed', accessToken: 'access-test-only', expiresInSeconds: 100 })
	})

	it('raises the reauthorization boundary on invalid_grant', async () => {
		const { remote } = harness([
			{ status: 400, body: '{"error":"invalid_grant"}' },
		])
		await expect(remote.refresh({
			clientId: 'client-test-only',
			clientSecret: 'secret-test-only',
			refreshToken: 'refresh-test-only',
		})).rejects.toThrow(ReauthorizationRequired)
	})

	it('requires me=true with a bounded permissionId', async () => {
		const { remote } = harness([
			{ status: 200, body: JSON.stringify({ user: { me: true, permissionId: '12345' } }) },
			{ status: 200, body: JSON.stringify({ user: { me: false, permissionId: '12345' } }) },
		])
		expect(await remote.fingerprint('access-test-only')).toEqual({ permissionId: '12345' })
		await expect(remote.fingerprint('access-test-only')).rejects.toThrow('did not identify')
	})
})

describe('upload', () => {
	const parent = 'root0folder0id0test0only'
	const fileId = 'unit0file0id0test0only'
	const origin = 'http://127.0.0.1:9'
	const total = CHUNK_BYTES + 5
	const bytes = new Uint8Array(total).map((_, index) => index % 251)

	const uploadWith = (script: Scripted[], session?: { uri: string, save: (uri: string) => void, clear: () => void }) => {
		const { remote, calls } = harness(script)
		const offsets: number[] = []
		const result = remote.upload({
			token: async () => 'access-test-only',
			fileId,
			name: 'opaque-test-only',
			parent,
			totalBytes: total,
			appProperties: { ajo_kind: 'unit' },
			read: (offset: number, length: number) => bytes.slice(offset, offset + length),
			session,
			saveOffset: (offset: number) => { offsets.push(offset) },
		})
		return { result, calls, offsets }
	}

	it('initiates, streams fixed chunks, and completes', async () => {
		const session = `${origin}/upload/session-test-only`
		const { result, offsets } = uploadWith([
			{
				status: 200,
				match: call => {
					expect(call.method).toBe('POST')
					expect(String(call.body)).toContain(`"id":"${fileId}"`)
					expect(call.headers['x-upload-content-length']).toBe(String(total))
				},
				headers: { location: session },
			},
			{
				status: 308,
				match: call => {
					expect(call.url).toBe(session)
					expect(call.headers['content-range']).toBe(`bytes 0-${CHUNK_BYTES - 1}/${total}`)
					expect((call.body as Uint8Array).length).toBe(CHUNK_BYTES)
				},
				headers: { range: `bytes=0-${CHUNK_BYTES - 1}` },
			},
			{
				status: 200,
				match: call => {
					expect(call.headers['content-range']).toBe(`bytes ${CHUNK_BYTES}-${total - 1}/${total}`)
					expect((call.body as Uint8Array).length).toBe(5)
				},
			},
		])
		expect(await result).toEqual({ existing: false })
		expect(offsets).toEqual([0, CHUNK_BYTES])
	})

	it('resumes a saved session from the server-confirmed offset', async () => {
		const saved = `${origin}/upload/saved-session-test-only`
		const cleared: string[] = []
		const { result, offsets } = uploadWith([
			{
				status: 308,
				match: call => {
					expect(call.url).toBe(saved)
					expect(call.headers['content-range']).toBe(`bytes */${total}`)
				},
				headers: { range: `bytes=0-${CHUNK_BYTES - 1}` },
			},
			{ status: 200 },
		], { uri: saved, save: () => {}, clear: () => { cleared.push('cleared') } })
		expect(await result).toEqual({ existing: false })
		expect(offsets).toEqual([CHUNK_BYTES])
		expect(cleared).toEqual([])
	})

	it('re-initiates once after an expired session and refuses to loop', async () => {
		const saved = `${origin}/upload/expired-session-test-only`
		const fresh = `${origin}/upload/fresh-session-test-only`
		const { result, offsets } = uploadWith([
			{ status: 404 },
			{ status: 200, headers: { location: fresh } },
			{ status: 308, headers: { range: `bytes=0-${CHUNK_BYTES - 1}` } },
			{ status: 200 },
		], { uri: saved, save: () => {}, clear: () => {} })
		expect(await result).toEqual({ existing: false })
		expect(offsets).toEqual([0, CHUNK_BYTES])
	})

	it('reports an existing object on initiation conflict', async () => {
		const { result } = uploadWith([
			{ status: 409 },
		])
		expect(await result).toEqual({ existing: true })
	})

	it('exhausts the restart budget on repeated 4xx failures', async () => {
		const sessions = [1, 2, 3].map(index => ({ status: 200, headers: { location: `${origin}/upload/s${index}` } }))
		const { result } = uploadWith([
			sessions[0],
			{ status: 403 },
			sessions[1],
			{ status: 403 },
			sessions[2],
			{ status: 403 },
		])
		await expect(result).rejects.toThrow('restart budget')
	})

	it('refuses a session URI from another origin', async () => {
		const { result } = uploadWith([
			{ status: 200, headers: { location: 'https://evil.example/upload' } },
		])
		await expect(result).rejects.toThrow('issuing origin')
	})
})

describe('root folder', () => {
	const fileId = 'root0folder0id0test0only'
	const folder = {
		id: fileId,
		mimeType: 'application/vnd.google-apps.folder',
		trashed: false,
		isAppAuthorized: true,
		appProperties: { ajo_schema: 'ajo.bkp/v1', ajo_kind: 'root' },
	}

	it('creates a metadata-only root and reports a conflict as existing', async () => {
		const { remote } = harness([
			{
				status: 200,
				match: call => {
					expect(call.method).toBe('POST')
					expect(call.url).toContain('/drive/v3/files?fields=')
					expect(String(call.body)).toContain('application/vnd.google-apps.folder')
				},
				body: JSON.stringify(folder),
			},
			{ status: 409 },
		])
		expect(await remote.createFolder({
			token: 'access-test-only',
			fileId,
			name: 'ajo-backups',
			appProperties: folder.appProperties,
		})).toEqual({ existing: false })
		expect(await remote.createFolder({
			token: 'access-test-only',
			fileId,
			name: 'ajo-backups',
			appProperties: folder.appProperties,
		})).toEqual({ existing: true })
	})

	it('rejects a created folder whose identity does not match', async () => {
		const { remote } = harness([
			{ status: 200, body: JSON.stringify({ ...folder, isAppAuthorized: false }) },
		])
		await expect(remote.createFolder({
			token: 'access-test-only',
			fileId,
			name: 'ajo-backups',
			appProperties: {},
		})).rejects.toThrow('identity does not match')
	})

	it('validates the sealed root by exact identity', async () => {
		const { remote } = harness([
			{ status: 200, body: JSON.stringify(folder) },
			{ status: 200, body: JSON.stringify({ ...folder, trashed: true }) },
			{ status: 404 },
		])
		expect(await remote.validateFolder({ token: 'access-test-only', fileId })).toBe(true)
		await expect(remote.validateFolder({ token: 'access-test-only', fileId }))
			.rejects.toThrow('identity does not match')
		await expect(remote.validateFolder({ token: 'access-test-only', fileId }))
			.rejects.toThrow('not reachable')
	})
})

describe('catalog listing and removal', () => {
	const parent = 'root0folder0id0test0only'

	it('consumes every page and returns the whole catalog', async () => {
		const { remote, calls } = harness([
			{
				status: 200,
				match: call => { expect(call.url.includes('pageToken')).toBe(false) },
				body: JSON.stringify({
					incompleteSearch: false,
					files: [{ id: 'file0id0page0one0test' }],
					nextPageToken: '2',
				}),
			},
			{
				status: 200,
				match: call => { expect(call.url).toContain('pageToken=2') },
				body: JSON.stringify({
					incompleteSearch: false,
					files: [{ id: 'file0id0page0two0test' }],
				}),
			},
		])
		const catalog = await remote.list({ token: 'access-test-only', parent })
		expect(catalog.map(file => file.id)).toEqual(['file0id0page0one0test', 'file0id0page0two0test'])
		expect(calls.length).toBe(2)
	})

	it('fails closed on an incomplete search or an invalid token', async () => {
		const { remote } = harness([
			{ status: 200, body: JSON.stringify({ incompleteSearch: true, files: [] }) },
			{ status: 200, body: JSON.stringify({ incompleteSearch: false, files: [], nextPageToken: '' }) },
		])
		await expect(remote.list({ token: 'access-test-only', parent }))
			.rejects.toThrow('complete search')
		await expect(remote.list({ token: 'access-test-only', parent }))
			.rejects.toThrow('invalid page token')
	})

	it('treats removal of a gone object as done and refuses other failures', async () => {
		const fileId = 'doomed0object0id0test'
		const { remote } = harness([
			{ status: 204 },
			{ status: 404 },
			{ status: 403 },
		])
		expect(await remote.remove({ token: 'access-test-only', fileId })).toBe(true)
		expect(await remote.remove({ token: 'access-test-only', fileId })).toBe(true)
		await expect(remote.remove({ token: 'access-test-only', fileId }))
			.rejects.toThrow('status 403')
	})
})

describe('verify', () => {
	const parent = 'root0folder0id0test0only'
	const fileId = 'unit0file0id0test0only'
	const total = CHUNK_BYTES + 5
	const bytes = new Uint8Array(total).map((_, index) => (index * 7) % 251)
	const localSha256 = sha256(bytes)

	const metadata = (overrides: Record<string, unknown> = {}) => JSON.stringify({
		id: fileId,
		size: String(total),
		sha256Checksum: localSha256,
		version: '2',
		parents: [parent],
		trashed: false,
		isAppAuthorized: true,
		capabilities: { canDownload: true },
		...overrides,
	})

	const verifyWith = (script: Scripted[]) => {
		const { remote } = harness(script)
		return remote.verify({
			token: async () => 'access-test-only',
			expected: { id: fileId, size: total, sha256: localSha256, parent },
			digest,
		})
	}

	it('reads every byte back and settles the three-way identity', async () => {
		const result = verifyWith([
			{ status: 200, body: metadata() },
			{
				status: 206,
				match: call => { expect(call.headers.range).toBe(`bytes=0-${CHUNK_BYTES - 1}`) },
				headers: { 'content-range': `bytes 0-${CHUNK_BYTES - 1}/${total}` },
				body: bytes.slice(0, CHUNK_BYTES),
			},
			{
				status: 206,
				match: call => { expect(call.headers.range).toBe(`bytes=${CHUNK_BYTES}-${total - 1}`) },
				headers: { 'content-range': `bytes ${CHUNK_BYTES}-${total - 1}/${total}` },
				body: bytes.slice(CHUNK_BYTES),
			},
		])
		expect(await result).toEqual({ version: '2' })
	})

	it('rejects tampered readback bytes', async () => {
		const tampered = bytes.slice()
		tampered[0] ^= 0xff
		const result = verifyWith([
			{ status: 200, body: metadata() },
			{
				status: 206,
				headers: { 'content-range': `bytes 0-${CHUNK_BYTES - 1}/${total}` },
				body: tampered.slice(0, CHUNK_BYTES),
			},
			{
				status: 206,
				headers: { 'content-range': `bytes ${CHUNK_BYTES}-${total - 1}/${total}` },
				body: tampered.slice(CHUNK_BYTES),
			},
		])
		await expect(result).rejects.toThrow('readback digest differs')
	})

	it('stops on metadata that names a different digest', async () => {
		const result = verifyWith([
			{ status: 200, body: metadata({ sha256Checksum: 'b'.repeat(64) }) },
		])
		await expect(result).rejects.toThrow('sha256Checksum differs')
	})

	it('rejects a drifted total in a ranged response', async () => {
		const result = verifyWith([
			{ status: 200, body: metadata() },
			{
				status: 206,
				headers: { 'content-range': `bytes 0-${CHUNK_BYTES - 1}/${total + 1}` },
				body: bytes.slice(0, CHUNK_BYTES),
			},
		])
		await expect(result).rejects.toThrow('total drifted')
	})
})
