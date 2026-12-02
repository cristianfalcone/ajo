import { createHash } from 'runtime:crypto'
import { readBytes, stat } from 'runtime:fs'

/** @param {Uint8Array} bytes */
export const hex = bytes => [...bytes].map(value => value.toString(16).padStart(2, '0')).join('')

/** An incremental SHA-256 for readback that never retains the object. */
export const digest = () => {
	const hasher = createHash('sha256')
	return {
		update: bytes => hasher.update(bytes),
		hex: () => hex(hasher.digest()),
	}
}

/**
 * The engine effects createRemote takes. Redirects are never followed, so a
 * bearer token only reaches the origin it was sent to.
 * @param {string | undefined} testOrigin
 */
export const driveDeps = testOrigin => ({
	request: async ({ url, method, headers, body, maxBody }) => {
		const response = await fetch(url, { method, headers, body, maxBody, redirect: 'manual' })
		return {
			status: response.status,
			header: name => response.headers.get(name) ?? undefined,
			body: async () => new Uint8Array(await response.arrayBuffer()),
		}
	},
	now: () => performance.now(),
	sleep: ms => new Promise(resolve => setTimeout(resolve, ms)),
	random: () => Math.random(),
	testOrigin,
})

/**
 * One private record: undefined when absent, otherwise a regular file of at
 * most 16384 bytes.
 * @param {string} path
 */
export const readRecord = path => {
	let found
	try { found = stat(path) } catch { return undefined }
	if (found.type !== 'file' || found.size <= 0 || found.size > 16384) {
		throw new Error(`record is not a bounded regular file: ${path}`)
	}
	return new TextDecoder().decode(readBytes(path, 0, found.size))
}
