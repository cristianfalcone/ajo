// The account database's way off the host. Two commands, one receipt:
//
//   node backup.mjs export <dest>   copy the live database, then verify the copy
//   node backup.mjs verify <file>   verify an existing copy (off-host, or a drill)
//
// The copy is better-sqlite3's online backup API — the only honest way to
// snapshot a WAL database that is being written: `cp` sees the main file
// without the WAL and ships torn state that PRAGMA integrity_check may even
// bless. Verification always runs against the COPY, never the source, because
// D8's rule is that an upload counts for nothing: what counts is what the
// destination can open, check, and count. The receipt prints the same schema
// from both commands so an export and its off-host verification are
// comparable line by line, and `verify` on a restored file is the first half
// of a restore drill.
//
// Fail-closed: every failure exits non-zero through one door, and an export
// deletes its partial copy on the way — a copy that fails its own
// verification is not a backup that mostly worked, it is debris that invites
// a restore. There is no --force and no overwrite; a destination that exists
// is refused, because a backup silently replacing another is how retention
// dies.

import { createHash } from 'node:crypto'
import { existsSync, readFileSync, renameSync, statSync, unlinkSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'

const refuse = (reason) => {
	const error = new Error(reason)
	error.refusal = true
	throw error
}

const receipt = (command, file, counts) => {
	process.stdout.write('ajo.admin.backup/v1\n')
	process.stdout.write(`command\t${command}\n`)
	process.stdout.write(`bytes\t${statSync(file).size}\n`)
	process.stdout.write(`sha256\t${createHash('sha256').update(readFileSync(file)).digest('hex')}\n`)
	process.stdout.write('integrity\tok\n')
	for (const [name, total] of counts) {
		process.stdout.write(`rows\t${name}\t${total}\n`)
	}
}

const main = async () => {
	const [command, target] = process.argv.slice(2)

	if (!['export', 'verify'].includes(command ?? '') || !target) {
		refuse('usage: backup.mjs export <dest> | verify <file>')
	}

	const { default: Database } = await import('better-sqlite3')

	// The verification half, always against a finished file on disk.
	// Readonly: verifying must not be able to change what it judges.
	const verify = (file) => {
		const copy = new Database(file, { readonly: true })

		try {
			const integrity = copy.pragma('integrity_check', { simple: true })
			if (integrity !== 'ok') refuse(`integrity_check: ${integrity}`)

			const orphans = copy.pragma('foreign_key_check')
			if (orphans.length > 0) refuse(`foreign_key_check: ${orphans.length} violations`)

			const tables = copy
				.prepare("select name from sqlite_master where type = 'table' and name not like 'sqlite_%' order by name")
				.all()
				.map(row => row.name)

			// An empty copy verifies perfectly and restores nothing: refuse it.
			if (tables.length === 0) refuse('the copy contains no tables')

			return tables.map(name => {
				const { total } = copy.prepare(`select count(*) as total from "${name.replaceAll('"', '""')}"`).get()
				return [name, total]
			})
		} finally {
			copy.close()
		}
	}

	if (command === 'verify') {
		if (!existsSync(target)) refuse(`no such file: ${target}`)
		receipt(command, target, verify(target))
		return
	}

	// export: the source must exist — exporting an absent database would mint
	// a perfectly verifiable empty copy, and "backup succeeded" would be a
	// lie with a green receipt.
	const source = process.env.AJO_DB
	if (!source) refuse('AJO_DB is not set')
	if (!existsSync(source)) refuse(`no database at ${source}`)
	if (existsSync(target)) refuse(`destination exists: ${target}`)

	const live = new Database(source, { readonly: true })

	try {
		await live.backup(target)

		// The artifact must be one self-contained file. The backup API copies
		// the source's WAL journal mode along with its pages, and a WAL-mode
		// file demands creating -shm beside it just to be READ — which a
		// read-only medium (the verify mount, an archived copy) refuses, found
		// live in the first drill. DELETE mode opens anywhere; the restore
		// flips it back to WAL at first boot, where every connection already
		// sets it.
		const flat = new Database(target)
		flat.pragma('journal_mode = DELETE')
		flat.close()

		receipt(command, target, verify(target))

		// The local marker: the watchdog's only honest source for "when was
		// the last backup taken". Written ONLY after a successful, verified
		// export, atomically, beside the database it copies. Failing to write
		// it must not fail the backup itself — the alert then ages toward
		// "backup overdue", which is the fail-visible direction.
		try {
			const marker = process.env.AJO_BACKUP_RECEIPT ?? join(dirname(source), 'backup-receipt.tsv')
			const staged = `${marker}.staging`
			writeFileSync(staged, [
				'ajo.backup.receipt/v1',
				`taken\t${Math.floor(Date.now() / 1000)}`,
				`bytes\t${statSync(target).size}`,
				`sha256\t${createHash('sha256').update(readFileSync(target)).digest('hex')}`,
				'',
			].join('\n'))
			renameSync(staged, marker)
		} catch {
			process.stderr.write('ajo_admin_backup_warning\treceipt not written\n')
		}
	} catch (error) {
		try { unlinkSync(target) } catch { /* nothing landed */ }
		throw error
	} finally {
		live.close()
	}
}

try {
	await main()
} catch (error) {
	process.stderr.write(`ajo_admin_backup_error\t${error?.refusal ? error.message : error?.message ?? 'failed'}\n`)
	process.exit(1)
}
