// Server-only host operations: one request line into the FIFO, one private
// receipt per request out. The host publishes each receipt by rename as
// <kind>.<id>.json in the read-only receipts leaf.

import { readText, stat, writePipe } from 'ajo-admin-host'
import { Failure } from 'ajo-kit'
import { randomBase64Url, sha256Hex } from 'ajo-kit/platform'
import { FIFO, RECEIPTS } from './files'
import { join } from './path'

/** What a read of a host file found. */
export type Read<T> = { kind: 'ok'; record: T } | { kind: 'missing' } | { kind: 'invalid' }

type Kind = 'ops' | 'deploy' | 'config' | 'domain'

/** The host's answer to one request. Kinds add their own fields. */
export type Receipt = {
	id: string
	kind: Kind
	target: string
	state: string
	detail: string
	/** Epoch seconds: when the outcome was published, or settled for deploy and config. */
	generated: number
	/** The lifecycle verb or domain operation answered. */
	operation?: string
	version?: string
	/** A deployment's App URL, on success. */
	url?: string
	/** A deployment's HTTPS state on success: `ready` or `pending <reason>`. */
	https?: string
	domain?: string
	challenge?: string
	expires?: number
}

// The states each kind's writer publishes; a receipt in any other is invalid.
const STATES: Record<Kind, string[]> = {
	ops: ['succeeded', 'failed', 'refused'],
	deploy: ['running', 'succeeded', 'failed', 'refused', 'interrupted'],
	config: ['running', 'succeeded', 'failed', 'refused', 'interrupted'],
	domain: ['pending', 'succeeded', 'failed', 'refused', 'interrupted'],
}
const ID = /^[A-Za-z0-9-]{1,64}$/

/** A fresh server-minted request id: 32 lowercase hex. */
export const id = () => sha256Hex(randomBase64Url(32)).slice(0, 32)

/** Whether the deploy mounted the FIFO, the receipts leaf and each named directory. */
export const mounted = (...directories: string[]) => {
	try { return stat(FIFO).type === 'fifo' && [RECEIPTS, ...directories].every(path => stat(path).type === 'directory') }
	catch { return false }
}

/**
 * Writes one request line. The non-blocking write is the only probe: a
 * missing FIFO, one without a reader and a full one all answer 503.
 */
export const send = (line: string) => {
	try { writePipe(FIFO, line) }
	catch (error) {
		throw new Failure(503, (error as { code?: string }).code === 'ENXIO'
			? 'The host agent is not listening'
			: 'Host operations are unavailable')
	}
}

/** Whether a filesystem error says the path does not exist. Engine errors
 * carry no errno code; their message names the cause. */
export const missing = (error: unknown) => {
	const failure = error as { code?: string; name?: string; message?: string }
	return failure.code === 'ENOENT' ||
		(failure.name === 'InternalError' && failure.message?.endsWith(': No such file or directory') === true)
}

/** Reads one JSON file of at most `limit` bytes that the host published. */
export const read = <T>(path: string, limit: number, parse: (value: unknown) => T | undefined): Read<T> => {
	let text: string
	try {
		const info = stat(path)
		if (info.type !== 'file' || info.size > limit) return { kind: 'invalid' }
		text = readText(path, { maxBytes: limit })
	} catch (error) {
		return { kind: missing(error) ? 'missing' : 'invalid' }
	}
	let record: T | undefined
	try { record = parse(JSON.parse(text)) } catch { return { kind: 'invalid' } }
	return record === undefined ? { kind: 'invalid' } : { kind: 'ok', record }
}

// A missing receipt means "not yet" only inside a mounted receipts leaf; an
// absent leaf would leave every request pending forever.
const leaf = () => {
	try { return stat(RECEIPTS).type === 'directory' }
	catch { return false }
}

/** The receipt of one request, bound to it by file name, kind, id and, when given, target. */
export const receipt = (kind: Kind, request: string, target?: string): Read<Receipt> => {
	if (!ID.test(request)) return { kind: 'invalid' }
	const found = read(join(RECEIPTS, `${kind}.${request}.json`), 4096, value => {
		const row = value as Receipt | null
		return row !== null && typeof row === 'object' && row.kind === kind && row.id === request &&
			typeof row.target === 'string' && (target === undefined || row.target === target) &&
			STATES[kind].includes(row.state) && typeof row.detail === 'string' &&
			Number.isSafeInteger(row.generated) && row.generated > 0 ? row : undefined
	})
	return found.kind === 'missing' && !leaf() ? { kind: 'invalid' } : found
}
