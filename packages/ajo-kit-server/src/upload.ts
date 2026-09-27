import { createHash } from 'node:crypto'
import { closeSync, constants, fstatSync, lstatSync, openSync, readSync } from 'node:fs'

const chunkSize = 512 * 1024
const requestTimeout = 30_000
const operationTimeout = 15 * 60_000
const idPattern = /^[a-f0-9]{32}$/
const states = ['submitted', 'running', 'succeeded', 'failed', 'refused', 'interrupted'] as const

/** An App base name: a lowercase label of at most 32 characters that starts with a letter. */
export const appPattern = /^[a-z](?:[a-z0-9-]{0,30}[a-z0-9])?$/

/** The deployment receipt fields the client acts on; pending states never imply failure or success. */
export interface Receipt {
	id: string
	state: typeof states[number]
	detail: unknown
	version: unknown
}

interface Reservation { size: number; sha256: string }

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
	let url: URL | undefined
	try { url = new URL(input) } catch {}
	if (!url || /[\x00-\x20\x7f]/.test(input) || url.protocol !== 'https:' || url.username || url.password || url.pathname !== '/' || url.search || url.hash) {
		throw new Failure('Token deployment requires an HTTPS origin, such as https://panel.example.com')
	}
	return url.origin
}

/** Creates a bounded token transport. Reading credentials precedes any build or network request. */
export function uploader(origin: string, file: string, target: string, io: Transport = {}) {
	const base = originOf(origin)
	const token = tokenFile(file)
	const fetch = io.fetch ?? globalThis.fetch
	const now = io.now ?? (() => performance.now())
	const sleep = io.sleep ?? (ms => new Promise(resolve => setTimeout(resolve, ms)))
	const report = io.report ?? console.log
	let deadline = 0

	async function request(method: string, path: string, body?: string | Buffer<ArrayBuffer>, offset?: number, until = deadline) {
		const remaining = until - now()
		if (remaining <= 0) throw new Failure('The deployment observation deadline was reached', 'deadline')
		// One deadline bounds the exchange and the body read; nothing else bounds a hostile response.
		const controller = new AbortController()
		const timer = setTimeout(() => controller.abort(), Math.min(requestTimeout, remaining))
		try {
			const response = await fetch(base + path, {
				method, redirect: 'error', signal: controller.signal,
				headers: {
					Authorization: 'Bearer ' + token, Accept: 'application/json',
					...(body !== undefined && { 'Content-Type': typeof body === 'string' ? 'application/json' : 'application/octet-stream', 'Content-Length': String(Buffer.byteLength(body)) }),
					...(offset !== undefined && { 'Upload-Offset': String(offset) }),
				},
				body,
			})
			if (response.status < 200 || response.status >= 300) {
				await response.body?.cancel()
				throw new Failure('The deployment request returned HTTP ' + response.status, 'http', response.status)
			}
			if (response.status === 204) { await response.body?.cancel(); return { status: 204, value: undefined } }
			try { return { status: response.status, value: await response.json() as unknown } }
			catch (error) { throw error instanceof SyntaxError ? invalid() : error }
		} catch (error) {
			if (error instanceof Failure) throw error
			throw new Failure('The deployment request could not be confirmed', 'network')
		} finally { clearTimeout(timer) }
	}
	/** Checks the echo of this client's reservation and returns its upload id. */
	function metadata(value: unknown, reserved: Reservation, offset: number, id?: string) {
		if (!object(value) || typeof value.id !== 'string' || !idPattern.test(value.id) || (id !== undefined && value.id !== id)
			|| value.target !== target || value.size !== reserved.size || value.sha256 !== reserved.sha256
			|| value.offset !== offset || value.state !== 'receiving') throw invalid()
		return value.id
	}
	function receipt(value: unknown, id: string, reserved?: Reservation): Receipt {
		if (!object(value) || value.id !== id || value.target !== target
			|| (reserved && (value.size !== reserved.size || value.sha256 !== reserved.sha256))
			|| !(states as readonly unknown[]).includes(value.state)
			|| (value.state === 'succeeded' && (typeof value.version !== 'string' || value.version === ''))) throw invalid()
		return value as unknown as Receipt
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
	async function observe(id: string, reserved?: Reservation, first?: Receipt): Promise<Receipt> {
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
					row = receipt(response.value, id, reserved)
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
		/** Uploads once, submits once, and retains uncertain deployment sources for recovery. The admin bounds the archive size. */
		async send(path: string) {
			deadline = now() + operationTimeout
			const { fd, size } = regular(path, Number.MAX_SAFE_INTEGER, 'The OCI archive must be a non-empty regular file')
			let id: string | undefined
			let submitted = false
			try {
				const hash = createHash('sha256')
				const buffer = Buffer.alloc(chunkSize)
				for (let offset = 0; offset < size; offset += chunkSize) {
					if (now() >= deadline) throw new Failure('The upload deadline was reached', 'deadline')
					const bytes = buffer.subarray(0, Math.min(chunkSize, size - offset))
					read(fd, bytes, offset); hash.update(bytes)
				}
				const reserved = { size, sha256: hash.digest('hex') }
				let created
				try { created = await request('POST', '/api/uploads', JSON.stringify({ target, ...reserved })) }
				catch (error) {
					if (error instanceof Failure && error.kind === 'http') throw error
					throw new Failure('Upload reservation was not confirmed; creation was not retried')
				}
				if (created.status !== 201) throw invalid()
				id = metadata(created.value, reserved, 0)
				for (let offset = 0; offset < size; offset += chunkSize) {
					const bytes = Buffer.alloc(Math.min(chunkSize, size - offset))
					read(fd, bytes, offset)
					for (let attempt = 1; ; attempt++) {
						try {
							const response = await request('PUT', '/api/uploads/' + id, bytes, offset)
							if (response.status !== 200) throw invalid()
							metadata(response.value, reserved, offset + bytes.length, id)
							break
						} catch (error) {
							if (attempt >= 3 || !(error instanceof Failure) || !(error.kind === 'network' || (error.kind === 'http' && retryable(error.status)))) throw error
							await sleep(250 * attempt)
						}
					}
				}
				report('Deployment recovery ID ' + id + '; observe with --resume ' + id)
				deadline = now() + operationTimeout
				submitted = true
				let first: Receipt | undefined
				try {
					const response = await request('POST', '/api/uploads/' + id + '/deploy')
					if (![200, 202].includes(response.status)) throw invalid()
					first = receipt(response.value, id, reserved)
					if ((response.status === 202) !== pending(first)) throw invalid()
				} catch (error) {
					// The server discards a source whose stored bytes do not match before recording any intent.
					if (error instanceof Failure && error.kind === 'http' && error.status === 422) throw new Failure('Upload digest mismatch; nothing was submitted', 'http', 422)
					if (!(error instanceof Failure) || !(error.kind === 'network' || (error.kind === 'http' && retryable(error.status)))) throw unconfirmed(id)
				}
				return await observe(id, reserved, first)
			} catch (error) {
				if (id && !submitted) await cancel(id)
				if (error instanceof Failure) throw error
				throw new Failure('The upload could not be completed')
			} finally { closeSync(fd) }
		},
	}
}
