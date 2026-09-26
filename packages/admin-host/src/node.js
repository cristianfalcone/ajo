// Dev-time shim: the engine face is the only production path.
import {
	closeSync,
	constants,
	fsyncSync,
	fstatSync,
	lstatSync,
	mkdirSync,
	opendirSync,
	openSync,
	readFileSync,
	readSync,
	renameSync,
	statfsSync,
	statSync,
	unlinkSync,
	watch,
	writeFileSync,
	writeSync,
} from 'node:fs'
import { hostname as hostName } from 'node:os'
import { dirname } from 'node:path'
import { createHash } from 'node:crypto'
import { digestFiles } from './digest.js'

const LIMIT = 8 * 1024 * 1024
let temporary = 0

const byteLimit = options => {
	const limit = options?.maxBytes ?? 1024 * 1024
	if (!Number.isSafeInteger(limit) || limit < 0 || limit > LIMIT) {
		throw new RangeError('maxBytes must be an integer from 0 to 8388608')
	}
	return limit
}

export const env = {
	get: name => process.env[name],
	set: (name, value) => { process.env[name] = value },
}

export const readText = (path, options) => {
	const limit = byteLimit(options)
	const value = readFileSync(path)
	if (value.byteLength > limit) throw new RangeError('filesystem read exceeds maxBytes')
	return value.toString('utf8')
}

export const stat = path => {
	const value = statSync(path)
	return {
		size: value.size,
		mtime: value.mtimeMs / 1000,
		type: value.isFile() ? 'file' : value.isDirectory() ? 'directory' : value.isFIFO() ? 'fifo' : 'other',
		...(value.birthtimeMs > 0 && { birthtime: value.birthtimeMs / 1000 }),
	}
}

export const statfs = path => {
	const value = statfsSync(path)
	return {
		totalBytes: Number(value.blocks) * Number(value.bsize),
		freeBytes: Number(value.bavail) * Number(value.bsize),
	}
}

export const watchDirectory = (path, callback) => {
	const watcher = watch(path, callback)
	watcher.on('error', () => watcher.close())
	watcher.unref()
	return () => watcher.close()
}

export const writeAtomic = (path, text) => {
	const staged = `${path}.ajo-${process.pid}-${temporary++}.tmp`
	let file
	try {
		file = openSync(staged, constants.O_WRONLY | constants.O_CREAT | constants.O_EXCL, 0o600)
		writeFileSync(file, text, 'utf8')
		fsyncSync(file)
		closeSync(file)
		file = undefined
		renameSync(staged, path)
	} catch (error) {
		if (file !== undefined) {
			try { closeSync(file) } catch { /* already closed */ }
		}
		try { unlinkSync(staged) } catch { /* nothing staged */ }
		throw error
	}
}

export const writePipe = (path, text) => {
	const file = openSync(path, constants.O_WRONLY | constants.O_NONBLOCK)
	try { writeSync(file, text) }
	finally { closeSync(file) }
}

export const hostname = hostName
export const uptimeSeconds = () => process.uptime()
export const rssBytes = () => process.memoryUsage.rss()
// Unref'd timers never block the dev/test host; the engine face routes
// shutdown to the reactor.
export const onShutdown = () => {}

// The engine's own bounds, mirrored so Node tests refuse what production refuses.
export const readBytes = (path, offset, length) => {
	if (!Number.isSafeInteger(offset) || offset < 0) throw new RangeError('offset must be a non-negative safe integer')
	if (!Number.isSafeInteger(length) || length < 0 || length > LIMIT) throw new RangeError('length must be an integer from 0 to 8388608')
	const file = openSync(path, constants.O_RDONLY | constants.O_NONBLOCK)
	try {
		const info = fstatSync(file)
		if (!info.isFile()) throw new TypeError('readBytes path must name a file')
		const value = new Uint8Array(length)
		let total = 0
		while (total < value.length) {
			const count = readSync(file, value, total, value.length - total, offset + total)
			if (!count) break
			total += count
		}
		return total === value.length ? value : value.slice(0, total)
	} finally { closeSync(file) }
}

const syncDirectory = path => {
	const directory = openSync(dirname(path), constants.O_RDONLY | constants.O_DIRECTORY)
	try { fsyncSync(directory) }
	finally { closeSync(directory) }
}

export const writeBytesCreate = (path, bytes) => {
	if (!(bytes instanceof Uint8Array)) throw new TypeError('writeBytesCreate requires a Uint8Array')
	if (bytes.byteLength > LIMIT) throw new RangeError('filesystem write exceeds limit')
	let file
	let created = false
	try {
		file = openSync(path, constants.O_WRONLY | constants.O_CREAT | constants.O_EXCL | constants.O_NOFOLLOW, 0o600)
		created = true
		writeFileSync(file, bytes)
		fsyncSync(file)
		closeSync(file)
		file = undefined
		syncDirectory(path)
	} catch (error) {
		if (file !== undefined) {
			try { closeSync(file) } catch { /* preserve the write error */ }
		}
		if (created) {
			try { unlinkSync(path); syncDirectory(path) } catch { /* caller retains its reservation until cleanup */ }
		}
		throw error
	}
}

export const makeDirectory = path => {
	mkdirSync(path, { mode: 0o700 })
	syncDirectory(path)
}

export const listDirectory = path => {
	const directory = opendirSync(path)
	const names = []
	try {
		for (let entry; (entry = directory.readSync());) {
			if (names.length === 4096) throw new RangeError('directory exceeds entry limit')
			names.push(entry.name)
		}
		return names.sort()
	} finally { directory.closeSync() }
}

export const removeFile = path => {
	if (!lstatSync(path).isFile()) throw new TypeError('removeFile path must name a regular file')
	unlinkSync(path)
	syncDirectory(path)
}

export const sha256Files = digestFiles(createHash, stat, readBytes)
