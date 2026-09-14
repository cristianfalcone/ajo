import app from 'runtime:app'
import * as filesystem from 'runtime:fs'
import * as ipc from 'runtime:ipc'
import { createHash } from 'runtime:crypto'

export const env = {
	get: name => app.env(name),
	set: () => { throw new TypeError('runtime application environment is immutable') },
}

export const readText = filesystem.readText
export const readRange = filesystem.readRange
export const stat = filesystem.stat
export const statfs = filesystem.statfs
export const watchDirectory = filesystem.watchDirectory
export const writeAtomic = filesystem.writeAtomic
export const writePipe = ipc.writePipe
export const hostname = app.hostname
export const uptimeSeconds = app.uptimeSeconds
export const rssBytes = app.rssBytes
export const onShutdown = callback => app.onShutdown(callback)

export const readBytes = filesystem.readBytes
export const writeBytesCreate = filesystem.writeBytesCreate
export const makeDirectory = filesystem.makeDirectory
export const listDirectory = filesystem.listDirectory
export const removeFile = filesystem.removeFile

export const sha256Files = files => {
	const hash = createHash('sha256')
	for (const { path, size } of files) {
		if (!Number.isSafeInteger(size) || size < 0) throw new RangeError('file size must be a non-negative safe integer')
		const info = stat(path)
		if (info.type !== 'file' || info.size !== size) throw new Error('file does not match its declared size')
		for (let offset = 0; offset < size; offset += 65536) {
			const length = Math.min(65536, size - offset)
			const bytes = readBytes(path, offset, length)
			if (bytes.length !== length) throw new Error('file changed during hashing')
			hash.update(bytes)
		}
	}
	return hash.digest().toHex()
}
