import app from 'runtime:app'
import * as filesystem from 'runtime:fs'
import * as ipc from 'runtime:ipc'
import { createHash } from 'runtime:crypto'
import { digestFiles } from './digest.js'

export const env = {
	get: name => app.env(name),
	set: () => { throw new TypeError('runtime application environment is immutable') },
}

export const readText = filesystem.readText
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

export const sha256Files = digestFiles(createHash, stat, readBytes)
