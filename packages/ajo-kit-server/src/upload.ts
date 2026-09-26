import { createHash } from 'node:crypto'
import { closeSync, constants, fstatSync, lstatSync, openSync, readSync } from 'node:fs'

const chunkSize = 512 * 1024
const archiveLimit = 128 * 1024 * 1024
const responseLimit = 8192
const requestTimeout = 30_000
const operationTimeout = 15 * 60_000
const idPattern = /^[a-f0-9]{32}$/
const hashPattern = /^[a-f0-9]{64}$/
const targetPattern = /^[a-z0-9](?:[a-z0-9-]{0,30}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,30}[a-z0-9])?)?$/

interface Tuple { id: string; target: string; size: number; sha256: string }
/** A validated deployment receipt; pending states never imply failure or success. */
export interface Receipt extends Tuple {
	created: number
	deadline: number
	state: 'submitted' | 'running' | 'succeeded' | 'failed' | 'refused' | 'interrupted'
	detail: string
	version: string
	finished: number
}

/** In-process test seams. Credentials are sent only by the HTTP client. */
export interface Transport {
	fetch?: typeof globalThis.fetch
	now?: () => number
	sleep?: (ms: number) => Promise<void>
	report?: (message: string) => void
}

class Failure extends Error {
	readonly kind: 'network' | 'protocol' | 'http' | 'deadline'
	readonly status: number
	constructor(message: string, kind: Failure['kind'] = 'protocol', status = 0) {
		super(message)
		this.kind = kind
		this.status = status
	}
}
const invalid = () => new Failure('The server returned an invalid deployment response')
const object = (value: unknown): value is Record<string, unknown> => value !== null && typeof value === 'object' && !Array.isArray(value)
const integer = (value: unknown, minimum = 0): value is number => typeof value === 'number' && Number.isSafeInteger(value) && value >= minimum
const retryable = (status: number) => [408, 409, 429].includes(status) || status >= 500
const pending = (row: Receipt) => row.state === 'submitted' || row.state === 'running'

function regular(path: string, maximum: number, label: string) {
	let fd: number | undefined
	try {
		if (!lstatSync(path).isFile()) throw new Error()
		fd = openSync(path, constants.O_RDONLY | (constants.O_NOFOLLOW ?? 0))
		const stat = fstatSync(fd)
		if (!stat.isFile() || !Number.isSafeInteger(stat.size) || stat.size < 1 || stat.size > maximum) throw new Error()
		return { fd, size: stat.size }
	} catch {
		if (fd !== undefined) closeSync(fd)
		throw new Failure(label)
	}
}
function read(fd: number, bytes: Buffer, offset: number) {
	let count = 0
	try {
		while (count < bytes.length) {
			const length = readSync(fd, bytes, count, bytes.length - count, offset + count)
			if (!length) throw new Error()
			count += length
		}
	} catch { throw new Failure('Cannot read the deployment file') }
}
function tokenFile(path: string) {
	const { fd, size } = regular(path, 4096, 'The token file must be a regular file of at most 4096 bytes')
	try {
		if (process.platform !== 'win32' && (fstatSync(fd).mode & 0o077) !== 0) throw new Failure('The token file must be private; remove group and other permissions')
		const bytes = Buffer.alloc(size)
		read(fd, bytes, 0)
		const token = bytes.toString('utf8').replace(/\r?\n$/, '')
		if (!/^[\x21-\x7e]{16,4096}$/.test(token)) throw new Failure('The token file must contain one plaintext bearer token')
		return token
	} finally { closeSync(fd) }
}

/** Validates an HTTPS origin without credentials, paths, query strings or fragments. */
export function originOf(input: string) {
	try {
		if (!/^https:\/\/[^/?#]+\/?$/i.test(input) || /[\x00-\x20\x7f@\\]/.test(input)) throw new Error()
		const url = new URL(input)
		if (input.trim() !== input || url.protocol !== 'https:' || url.username || url.password || url.pathname !== '/'
			|| input.includes('?') || input.includes('#') || input.includes('\\')) throw new Error()
		return url.origin
	} catch { throw new Failure('Token deployment requires an HTTPS origin, such as https://panel.example.com') }
}

/** Creates a bounded token transport. Reading credentials precedes any build or network request. */
export function uploader(origin: string, file: string, target: string, io: Transport = {}) {
	const base = originOf(origin)
	if (!targetPattern.test(target)) throw new Failure('The App target is invalid')
	const token = tokenFile(file)
	const fetch = io.fetch ?? globalThis.fetch
	const now = io.now ?? (() => performance.now())
	const sleep = io.sleep ?? (ms => new Promise(resolve => setTimeout(resolve, ms)))
	const report = io.report ?? console.log
	let deadline = 0

	async function request(method: string, path: string, body?: string | Buffer<ArrayBuffer>, offset?: number, until = deadline) {
		const remaining = until - now()
		if (remaining <= 0) throw new Failure('The deployment observation deadline was reached', 'deadline')
		const controller = new AbortController()
		let timer: ReturnType<typeof setTimeout> | undefined
		const timeout = new Promise<never>((_, reject) => {
			timer = setTimeout(() => {
				controller.abort()
				reject(new Failure('The deployment request timed out', 'network'))
			}, Math.min(requestTimeout, remaining))
		})
		const run = async () => {
			let response: Response | undefined
			try {
				response = await fetch(base + path, {
					method, redirect: 'error', signal: controller.signal,
					headers: {
						Authorization: 'Bearer ' + token, Accept: 'application/json',
						...(body !== undefined && { 'Content-Type': typeof body === 'string' ? 'application/json' : 'application/octet-stream', 'Content-Length': String(Buffer.byteLength(body)) }),
						...(offset !== undefined && { 'Upload-Offset': String(offset) }),
					},
					body,
				})
				if (response.redirected || (response.status >= 300 && response.status < 400)) throw invalid()
				if (response.status < 200 || response.status >= 300) {
					await response.body?.cancel()
					throw new Failure('The deployment request returned HTTP ' + response.status, 'http', response.status)
				}
				if (response.status === 204) { await response.body?.cancel(); return { status: 204, value: undefined } }
				const declared = response.headers.get('content-length')
				if (declared !== null && (!/^[0-9]+$/.test(declared) || Number(declared) > responseLimit)) throw invalid()
				const reader = response.body?.getReader()
				if (!reader) throw invalid()
				const bytes = new Uint8Array(responseLimit)
				let length = 0
				try {
					for (;;) {
						const next = await reader.read()
						if (next.done) break
						if (length + next.value.length > responseLimit) throw invalid()
						bytes.set(next.value, length)
						length += next.value.length
					}
				} finally { await reader.cancel(); reader.releaseLock() }
				try { return { status: response.status, value: JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(bytes.subarray(0, length))) as unknown } }
				catch { throw invalid() }
			} catch (error) {
				controller.abort()
				if (error instanceof Failure) throw error
				throw new Failure('The deployment request could not be confirmed', 'network')
			}
		}
		try { return await Promise.race([run(), timeout]) }
		finally { clearTimeout(timer) }
	}
	function tuple(value: unknown, expected?: Tuple): asserts value is Tuple {
		if (!object(value) || typeof value.id !== 'string' || !idPattern.test(value.id) || value.target !== target
			|| !integer(value.size, 1) || value.size > archiveLimit || typeof value.sha256 !== 'string' || !hashPattern.test(value.sha256)
			|| (expected && (value.id !== expected.id || value.size !== expected.size || value.sha256 !== expected.sha256))) throw invalid()
	}
	function metadata(value: unknown, expected: Omit<Tuple, 'id'> | Tuple, offset: number, state: string) {
		tuple(value, 'id' in expected ? expected : undefined)
		const row = value as Tuple & Record<string, unknown>
		const limits = row.limits
		if (row.size !== expected.size || row.sha256 !== expected.sha256 || row.offset !== offset || row.state !== state
			|| !integer(row.created, 1) || !integer(row.expiry, row.created + 1) || !object(limits)
			|| limits.chunk !== chunkSize || !integer(limits.size, row.size) || limits.size > archiveLimit
			|| !integer(limits.account, 1) || !integer(limits.total, 1) || !integer(limits.lifetime, 1)
			|| !integer(limits.reserve) || row.expiry - row.created > limits.lifetime) throw invalid()
		return { id: row.id, target, size: row.size, sha256: row.sha256 }
	}
	function receipt(value: unknown, id: string, expected?: Tuple, previous?: Receipt): Receipt {
		tuple(value, expected)
		const row = value as Tuple & Record<string, unknown>
		if (row.id !== id || !integer(row.created, 1) || !integer(row.deadline, 1) || row.deadline !== Math.floor(row.created / 1000) + 120
			|| typeof row.state !== 'string' || !['submitted', 'running', 'succeeded', 'failed', 'refused', 'interrupted'].includes(row.state)
			|| typeof row.detail !== 'string' || !/^[a-z][a-z0-9_]{0,79}$/.test(row.detail)
			|| typeof row.version !== 'string' || (row.version !== '' && !/^v[1-9][0-9]{0,11}$/.test(row.version))
			|| !integer(row.finished) || row.finished % 1000 !== 0
			|| (previous && (row.created !== previous.created || row.deadline !== previous.deadline))) throw invalid()
		const result = row as unknown as Receipt
		if (pending(result) ? result.finished !== 0 : result.finished < Math.max(1000, Math.floor(result.created / 1000) * 1000)) throw invalid()
		if (result.state === 'succeeded' && result.version === '') throw invalid()
		return result
	}
	async function cancel(id: string) {
		try {
			const response = await request('DELETE', '/api/uploads/' + id, undefined, undefined, now() + requestTimeout)
			if (response.status !== 204) throw invalid()
		} catch (error) {
			if (error instanceof Failure && error.kind === 'http' && error.status === 404) return
			report('Upload cleanup was not confirmed; upload ID ' + id)
		}
	}
	const unconfirmed = (id: string) => new Failure('Deployment outcome is unconfirmed; resume observation with --resume ' + id + ' and the same --token file')
	async function observe(id: string, expected?: Tuple, first?: Receipt): Promise<Receipt> {
		let row = first
		try {
			for (;;) {
				if (row && !pending(row)) {
					await cancel(id)
					if (row.state !== 'succeeded') throw new Failure('Deployment ' + row.state + (row.detail === 'previous_restored' ? '; previous App restored' : '') + '; recovery ID ' + id, 'http')
					return row
				}
				if (now() >= deadline) throw unconfirmed(id)
				if (row) await sleep(Math.min(1000, deadline - now()))
				try {
					const response = await request('GET', '/api/uploads/' + id + '/deploy')
					if (response.status !== 200) throw invalid()
					row = receipt(response.value, id, expected ?? row, row)
					expected ??= row
				} catch (error) {
					if (!(error instanceof Failure) || !((error.kind === 'network') || (error.kind === 'http' && (error.status === 404 || retryable(error.status))))) throw unconfirmed(id)
					await sleep(Math.min(1000, Math.max(0, deadline - now())))
				}
			}
		} catch (error) {
			if (error instanceof Failure && error.kind === 'http') throw error
			throw unconfirmed(id)
		}
	}
	return {
		/** Builds no image and observes only this credential's existing deployment identity. */
		async resume(id: string) {
			if (!idPattern.test(id)) throw new Failure('--resume requires a 32-character lowercase deployment ID')
			deadline = now() + operationTimeout
			report('Observing deployment ID ' + id)
			return observe(id)
		},
		/** Uploads once, submits once, and retains uncertain deployment sources for recovery. */
		async send(path: string) {
			deadline = now() + operationTimeout
			const { fd, size } = regular(path, archiveLimit, 'The OCI archive must be a regular file between 1 byte and 128 MiB')
			let reserved: Tuple | undefined
			let submitted = false
			try {
				const hash = createHash('sha256')
				const buffer = Buffer.alloc(chunkSize)
				for (let offset = 0; offset < size; offset += chunkSize) {
					if (now() >= deadline) throw new Failure('The upload deadline was reached', 'deadline')
					const bytes = buffer.subarray(0, Math.min(chunkSize, size - offset))
					read(fd, bytes, offset); hash.update(bytes)
				}
				const expected = { target, size, sha256: hash.digest('hex') }
				let created
				try { created = await request('POST', '/api/uploads', JSON.stringify(expected)) }
				catch (error) {
					if (error instanceof Failure && error.kind === 'http') throw error
					throw new Failure('Upload reservation was not confirmed; creation was not retried')
				}
				if (created.status !== 201) throw invalid()
				reserved = metadata(created.value, expected, 0, 'receiving')
				for (let offset = 0; offset < size; offset += chunkSize) {
					const bytes = Buffer.alloc(Math.min(chunkSize, size - offset))
					read(fd, bytes, offset)
					for (let attempt = 1; ; attempt++) {
						try {
							const response = await request('PUT', '/api/uploads/' + reserved.id, bytes, offset)
							if (response.status !== 200) throw invalid()
							metadata(response.value, reserved, offset + bytes.length, 'receiving')
							break
						} catch (error) {
							if (attempt >= 3 || !(error instanceof Failure) || !(error.kind === 'network' || (error.kind === 'http' && retryable(error.status)))) throw error
							await sleep(250 * attempt)
						}
					}
				}
				report('Deployment recovery ID ' + reserved.id + '; observe with --resume ' + reserved.id)
				deadline = now() + operationTimeout
				submitted = true
				let first: Receipt | undefined
				try {
					const response = await request('POST', '/api/uploads/' + reserved.id + '/deploy')
					if (![200, 202].includes(response.status)) throw invalid()
					first = receipt(response.value, reserved.id, reserved)
					if ((response.status === 202) !== pending(first)) throw invalid()
				} catch (error) {
					// The server discards a source whose stored bytes do not match before recording any intent.
					if (error instanceof Failure && error.kind === 'http' && error.status === 422) throw new Failure('Upload digest mismatch; nothing was submitted', 'http', 422)
					if (!(error instanceof Failure) || !(error.kind === 'network' || (error.kind === 'http' && retryable(error.status)))) throw unconfirmed(reserved.id)
				}
				return await observe(reserved.id, reserved, first)
			} catch (error) {
				if (reserved && !submitted) await cancel(reserved.id)
				if (error instanceof Failure) throw error
				throw new Failure('The upload could not be completed')
			} finally { closeSync(fd) }
		},
	}
}
