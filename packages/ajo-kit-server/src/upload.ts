import { createHash } from 'node:crypto'
import { closeSync, constants, fstatSync, lstatSync, openSync, readSync } from 'node:fs'
import https from 'node:https'
import type { LookupFunction } from 'node:net'
import { Readable } from 'node:stream'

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
	/** The App's address, on a success. */
	url?: string
	/** `ready` or `pending <reason>`, on a success. */
	https?: unknown
}

interface Reservation { size: number; sha256: string }

/** What the transport asks of `fetch`: the response, or a rejection. */
type Fetch = (url: string, init: { method: string; redirect: 'error'; signal: AbortSignal; headers: Record<string, string>; body?: string | Buffer<ArrayBuffer> }) => Promise<Response>

/** Progress lines, the requests' `fetch` (global fetch by default; `local` for a local host), and in-process test seams. Credentials are sent only by the HTTP client. */
export interface Transport {
	report: (line: string) => void
	fetch?: Fetch
	now?: () => number
	sleep?: (ms: number) => Promise<void>
}

/** An expected failure: `code` is the kit runner's; `kind` and `status` drive retries. */
export class Failure extends Error {
	readonly code: string
	readonly kind: 'network' | 'protocol' | 'http' | 'deadline'
	readonly status: number
	readonly next?: string
	constructor(message: string, code: string, kind: Failure['kind'] = 'protocol', status = 0, next?: string) {
		super(message)
		this.code = code
		this.kind = kind
		this.status = status
		this.next = next
	}
}
/** An expected failure in the kit runner's output contract, outside the token transport. */
export const failure = (code: string, message: string, next: string | null) => Object.assign(new Error(message), { code, next })
const invalid = () => new Failure('The server returned an invalid deployment response', 'deploy_failed')
const object = (value: unknown): value is Record<string, unknown> => value !== null && typeof value === 'object' && !Array.isArray(value)
const retryable = (status: number) => [408, 409, 429].includes(status) || status >= 500
const pending = (row: Receipt) => row.state === 'submitted' || row.state === 'running'

function regular(path: string, maximum: number, label: string, code: string) {
	let fd: number | undefined
	try {
		if (!lstatSync(path).isFile()) throw new Error()
		fd = openSync(path, constants.O_RDONLY | (constants.O_NOFOLLOW ?? 0))
		const stat = fstatSync(fd)
		if (!stat.isFile() || !Number.isSafeInteger(stat.size) || stat.size < 1 || stat.size > maximum) throw new Error()
		return { fd, size: stat.size }
	} catch {
		if (fd !== undefined) closeSync(fd)
		throw new Failure(label, code)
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
	} catch { throw new Failure('Cannot read the deployment file', 'deploy_failed') }
}
function tokenFile(path: string) {
	const { fd, size } = regular(path, 4096, 'The token file ' + path + ' must be a regular file of at most 4096 bytes', 'credential_missing')
	try {
		const stat = fstatSync(fd)
		if (process.platform !== 'win32' && (stat.uid !== process.getuid!() || (stat.mode & 0o077) !== 0)) {
			throw new Failure('The token file ' + path + ' must be yours and private', 'credential_missing', 'protocol', 0, 'chmod 600 ' + path)
		}
		const bytes = Buffer.alloc(size)
		read(fd, bytes, 0)
		const token = bytes.toString('utf8').replace(/\r?\n$/, '')
		if (!/^[\x21-\x7e]{16,4096}$/.test(token)) throw new Failure('The token file ' + path + ' must contain one plaintext bearer token', 'credential_missing')
		return token
	} finally { closeSync(fd) }
}

/**
 * The transport's `fetch` for a local host: node:https that trusts only `ca`
 * and resolves names with `lookup`, for these requests alone, as fetch takes
 * neither on Node 22. It follows no redirect, so the transport refuses its status.
 */
export function local(ca: string, lookup: LookupFunction): Fetch {
	return (url, { method, headers, body, signal }) => new Promise((resolve, reject) => {
		const request = https.request(url, { method, headers, signal, ca, lookup, agent: false }, response => {
			const status = response.statusCode!
			// A Response takes no body with these statuses, and closing the socket stops one a 205 may
			// still send; aborting `signal` errors any other body being read.
			const empty = [204, 205, 304].includes(status)
			if (empty) response.destroy()
			try { resolve(new Response(empty ? null : Readable.toWeb(response) as ReadableStream<Uint8Array>, { status })) }
			catch (error) { response.destroy(); reject(error) }
		})
		request.on('error', reject)
		request.end(body)
	})
}

/** Validates an HTTPS origin without credentials, paths, query strings or fragments. */
export function originOf(input: string) {
	let url: URL | undefined
	try { url = new URL(input) } catch {}
	if (!url || /[\x00-\x20\x7f]/.test(input) || url.protocol !== 'https:' || url.username || url.password || url.pathname !== '/' || url.search || url.hash) {
		throw new Failure('Token deployment requires an HTTPS origin, such as https://panel.example.com', 'host_unknown')
	}
	return url.origin
}

/** Creates a bounded token transport. Reading credentials precedes any build or network request. */
export function uploader(origin: string, file: string, target: string, io: Transport) {
	const base = originOf(origin)
	const token = tokenFile(file)
	const fetch = io.fetch ?? globalThis.fetch
	const now = io.now ?? (() => performance.now())
	const sleep = io.sleep ?? (ms => new Promise(resolve => setTimeout(resolve, ms)))
	const { report } = io
	let deadline = 0

	async function request(method: string, path: string, body?: string | Buffer<ArrayBuffer>, offset?: number, until = deadline) {
		const remaining = until - now()
		if (remaining <= 0) throw new Failure('The deployment deadline was reached', 'host_unreachable', 'deadline')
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
				const status = response.status
				throw new Failure('The deployment request returned HTTP ' + status, status === 401 || status === 403 ? 'credential_rejected' : 'deploy_refused', 'http', status)
			}
			if (response.status === 204) { await response.body?.cancel(); return { status: 204, value: undefined } }
			try { return { status: response.status, value: await response.json() as unknown } }
			catch (error) { throw error instanceof SyntaxError ? invalid() : error }
		} catch (error) {
			if (error instanceof Failure) throw error
			throw new Failure('The deployment request could not be confirmed', 'host_unreachable', 'network')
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
			|| (value.state === 'succeeded' && (typeof value.version !== 'string' || value.version === ''
				|| typeof value.url !== 'string' || !value.url.startsWith('https://')))) throw invalid()
		return value as unknown as Receipt
	}
	async function cancel(id: string) {
		try {
			const response = await request('DELETE', '/api/uploads/' + id, undefined, undefined, now() + requestTimeout)
			if (response.status !== 204) throw invalid()
		} catch (error) {
			if (error instanceof Failure && error.kind === 'http' && error.status === 404) return
			report('○ Upload cleanup was not confirmed; upload ID ' + id)
		}
	}
	const unconfirmed = (id: string) => new Failure('The outcome of deployment ' + id + ' is unconfirmed', 'deploy_unconfirmed', 'protocol', 0, 'pnpm kit deploy --resume ' + id)
	/** Waits for this deployment's terminal receipt, whatever its state. */
	async function observe(id: string, reserved?: Reservation, first?: Receipt): Promise<Receipt> {
		let row = first
		try {
			for (;;) {
				if (row && !pending(row)) {
					await cancel(id)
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
		} catch {
			throw unconfirmed(id)
		}
	}
	return {
		/** Builds no image and observes only this credential's existing deployment identity. */
		async resume(id: string) {
			if (!idPattern.test(id)) throw new Failure('--resume takes a 32-character lowercase deployment ID', 'usage', 'protocol', 0, 'pnpm kit deploy --resume <id>')
			deadline = now() + operationTimeout
			report('○ Observing deployment ' + id)
			return observe(id)
		},
		/** Uploads once, submits once, and retains uncertain deployment sources for recovery. The admin bounds the archive size. */
		async send(path: string) {
			deadline = now() + operationTimeout
			const { fd, size } = regular(path, Number.MAX_SAFE_INTEGER, 'The OCI archive must be a non-empty regular file', 'deploy_failed')
			let id: string | undefined
			let submitted = false
			try {
				const hash = createHash('sha256')
				const buffer = Buffer.alloc(chunkSize)
				for (let offset = 0; offset < size; offset += chunkSize) {
					if (now() >= deadline) throw new Failure('The upload deadline was reached', 'host_unreachable', 'deadline')
					const bytes = buffer.subarray(0, Math.min(chunkSize, size - offset))
					read(fd, bytes, offset); hash.update(bytes)
				}
				const reserved = { size, sha256: hash.digest('hex') }
				let created
				try { created = await request('POST', '/api/uploads', JSON.stringify({ target, ...reserved })) }
				catch (error) {
					if (error instanceof Failure && error.kind === 'http') throw error
					throw new Failure('Upload reservation was not confirmed; creation was not retried', 'host_unreachable')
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
				report('○ Deployment ' + id + ': pnpm kit deploy --resume ' + id + ' observes it if this command stops')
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
					if (error instanceof Failure && error.kind === 'http' && error.status === 422) throw new Failure('Upload digest mismatch; nothing was submitted', 'deploy_failed', 'http', 422)
					if (!(error instanceof Failure) || !(error.kind === 'network' || (error.kind === 'http' && retryable(error.status)))) throw unconfirmed(id)
				}
				return await observe(id, reserved, first)
			} catch (error) {
				if (id && !submitted) await cancel(id)
				if (error instanceof Failure) throw error
				throw new Failure('The upload could not be completed', 'deploy_failed')
			} finally { closeSync(fd) }
		},
	}
}
