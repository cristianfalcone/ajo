import app from 'runtime:app'
import { applyPages, readBytes, removeFile, sha256File, stat, writeBytesAtomic } from 'runtime:fs'
import open from 'runtime:sqlite'
import { canonicalizeSqliteImage } from './sqlite.js'

const root = '/ajo/restore'
const hash = /^[0-9a-f]{64}$/
const message = error => error instanceof Error ? error.message : String(error ?? 'failed')

const path = value => {
	if (typeof value !== 'string' || value === root || !value.startsWith(`${root}/`) ||
		value.includes('\\') || value.split('/').some((part, index) => index && (!part || part === '.' || part === '..'))) {
		throw new Error(`restore proof paths must be normalized beneath ${root}`)
	}
	return value
}

const verifyHash = (label, target, expected) => {
	if (typeof expected !== 'string' || !hash.test(expected)) {
		throw new Error(`restore proof expected ${label} sha256 is invalid`)
	}
	if (sha256File(target) !== expected) throw new Error(`restore proof ${label} sha256 mismatch`)
}

try {
	if (app.data !== root) throw new Error(`AJO_DATA must be ${root}`)
	const [command, ...arguments_] = app.argv
	if (command === 'normalize' && arguments_.length === 1) {
		const target = path(arguments_[0])
		const found = stat(target)
		if (found.type !== 'file') throw new Error(`restore proof input is not a file: ${target}`)
		const database = open(target, { readonly: false, create: false })
		try {
			if (database.prepare('PRAGMA journal_mode=DELETE').get().journal_mode !== 'delete') {
				throw new Error('restore proof could not normalize journal mode')
			}
		} finally {
			database.close()
		}
		const normalized = stat(target)
		if (normalized.type !== 'file') throw new Error(`restore proof input is not a file: ${target}`)
		const image = readBytes(target, 0, normalized.size)
		if (!(image instanceof Uint8Array) || image.length !== normalized.size) {
			throw new Error('restore proof could not read the complete SQLite image')
		}
		writeBytesAtomic(target, canonicalizeSqliteImage(image))
		console.log(`ajo.bkp.restore-proof/v1\nsha256\t${sha256File(target)}`)
	} else if (command === 'apply' && arguments_.length === 6) {
		const parent = path(arguments_[0])
		const parentHash = arguments_[1]
		const delta = path(arguments_[2])
		const deltaHash = arguments_[3]
		const output = path(arguments_[4])
		const resultHash = arguments_[5]
		for (const input of [parent, delta]) {
			if (stat(input).type !== 'file') throw new Error(`restore proof input is not a file: ${input}`)
		}
		verifyHash('parent', parent, parentHash)
		verifyHash('delta', delta, deltaHash)
		if (typeof resultHash !== 'string' || !hash.test(resultHash)) {
			throw new Error('restore proof expected result sha256 is invalid')
		}
		applyPages(parent, delta, output)
		try { verifyHash('result', output, resultHash) } catch (error) {
			try { removeFile(output) } catch (cleanupError) {
				throw new Error(`${message(error)}; output cleanup failed: ${message(cleanupError)}`)
			}
			throw error
		}
		console.log(`ajo.bkp.restore-proof/v1\nsha256\t${resultHash}`)
	} else {
		throw new Error('usage: restore-proof apply <parent> <parent-sha256> <delta> <delta-sha256> <output> <result-sha256> | normalize <database>')
	}
} catch (error) {
	throw `ajo_backup_restore_proof_error\t${error instanceof Error ? error.message : String(error ?? 'failed')}`
}
