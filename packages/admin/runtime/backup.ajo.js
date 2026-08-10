// The account database's engine-native backup entry:
//
//   ajo <artifact> export <dest>
//   ajo <artifact> verify <file>
//
// It owns the receipts and DATABASE_PATH/AJO_BACKUP_RECEIPT environment
// contract. The sealed artifact deliberately requires AJO_DATA=/ajo/data,
// confines every database/receipt argument beneath that declared root, and
// refuses surplus arguments.

import app from 'runtime:app'
import { sha256File, stat, writeAtomic } from 'runtime:fs'
import open, { backup } from 'runtime:sqlite'

const root = '/ajo/data'

const refuse = reason => { throw new Error(reason) }

const path = (value, label) => {
	if (typeof value !== 'string' || value === root || !value.startsWith(`${root}/`) ||
		value.includes('\\') || value.split('/').some((part, index) => index && (!part || part === '.' || part === '..'))) {
		refuse(`${label} must be an absolute normalized file path beneath ${root}`)
	}
	return value
}

const databasePath = value => {
	if (value === ':memory:') refuse(`DATABASE_PATH must name a file beneath ${root}`)
	return path(value.startsWith('/') ? value : `${root}/${value.replace(/^\.\//, '')}`, 'DATABASE_PATH')
}

const file = (value, reason) => {
	try {
		if (stat(value).type !== 'file') refuse(reason)
	} catch {
		refuse(reason)
	}
}

const exists = value => {
	try { stat(value); return true } catch { return false }
}

const directory = value => {
	const parent = value.slice(0, value.lastIndexOf('/'))
	let details
	try { details = stat(parent) } catch { refuse(`destination directory does not exist: ${parent}`) }
	if (details.type !== 'directory') refuse(`destination directory is not a directory: ${parent}`)
}

const quote = name => `"${name.split('"').join('""')}"`

const counts = database => {
	const tables = database.prepare(
		"select name from sqlite_master where type = 'table' and name not like 'sqlite_%' order by name",
	).all().map(row => row.name)
	if (!tables.length) refuse('the copy contains no tables')
	return tables.map(name => [name, database.prepare(`select count(*) as total from ${quote(name)}`).get().total])
}

const inspect = value => {
	const database = open(value, { readonly: true, create: false })
	try {
		const integrity = database.prepare('PRAGMA integrity_check').all()
		if (integrity.length !== 1 || integrity[0].integrity_check !== 'ok') {
			refuse(`integrity_check: ${integrity[0]?.integrity_check ?? 'failed'}`)
		}
		const orphans = database.prepare('PRAGMA foreign_key_check').all()
		if (orphans.length) refuse(`foreign_key_check: ${orphans.length} violations`)
		const mode = database.prepare('PRAGMA journal_mode').get().journal_mode
		if (mode !== 'delete') refuse(`journal_mode: expected delete, got ${mode}`)
		return counts(database)
	} finally {
		database.close()
	}
}

const compare = (source, copy) => {
	if (source.length !== copy.length) refuse('row-count verification: table set differs')
	for (let index = 0; index < source.length; index++) {
		const [name, total] = source[index]
		if (copy[index][0] !== name) refuse('row-count verification: table set differs')
		if (copy[index][1] !== total) {
			refuse(`row-count verification: ${name} source ${total} copy ${copy[index][1]}`)
		}
	}
}

const result = (command, target, rows) => {
	const bytes = stat(target).size
	const sha256 = sha256File(target)
	console.log([
		'ajo.admin.backup/v1',
		`command\t${command}`,
		`bytes\t${bytes}`,
		`sha256\t${sha256}`,
		'integrity\tok',
		...rows.map(([name, total]) => `rows\t${name}\t${total}`),
	].join('\n'))
	return { bytes, sha256 }
}

const main = () => {
	if (app.data !== root) refuse(`AJO_DATA must be ${root}`)
	const [command, argument, ...extra] = app.argv
	if (!['export', 'verify'].includes(command ?? '') || !argument || extra.length) {
		refuse('usage: backup.ajo.js export <dest> | verify <file>')
	}
	const target = path(argument, command === 'export' ? 'destination' : 'file')

	if (command === 'verify') {
		file(target, `no such file: ${target}`)
		result(command, target, inspect(target))
		return
	}

	const configured = app.env('DATABASE_PATH')
	if (!configured) refuse('DATABASE_PATH is not set')
	const source = databasePath(configured)
	file(source, `no database at ${source}`)
	if (exists(target)) refuse(`destination exists: ${target}`)
	directory(target)
	let marker
	try {
		const configuredReceipt = app.env('AJO_BACKUP_RECEIPT')
		marker = configuredReceipt ? path(configuredReceipt, 'AJO_BACKUP_RECEIPT') :
			`${source.slice(0, source.lastIndexOf('/'))}/backup-receipt.tsv`
		if (marker === source || marker === target) refuse('receipt path collides with a database file')
	} catch {
		marker = undefined
	}

	const live = open(source, { readonly: true, create: false })
	let snapshot
	try {
		live.exec('BEGIN')
		try {
			snapshot = counts(live)
			backup(live, target)
			live.exec('COMMIT')
		} catch (error) {
			try { live.exec('ROLLBACK') } catch {}
			throw error
		}
	} finally {
		live.close()
	}

	const copied = inspect(target)
	compare(snapshot, copied)
	const complete = result(command, target, copied)
	try {
		if (!marker) throw new Error('receipt path is invalid')
		writeAtomic(marker, [
			'ajo.backup.receipt/v1',
			`taken\t${Math.floor(Date.now() / 1000)}`,
			`bytes\t${complete.bytes}`,
			`sha256\t${complete.sha256}`,
			'',
		].join('\n'))
	} catch {
		console.error('ajo_admin_backup_warning\treceipt not written')
	}
}

try {
	main()
} catch (error) {
	throw `ajo_admin_backup_error\t${error instanceof Error ? error.message : String(error ?? 'failed')}`
}
