// Test-only black-box inspector for backup.sh. The builder intentionally has
// no sqlite3 CLI, so this separately sealed helper checks SQLite through the
// same runtime binding without adding a production command to the artifact.

import app from 'runtime:app'
import open from 'runtime:sqlite'

const quote = name => `"${name.split('"').join('""')}"`
const inspect = path => {
	const database = open(path, { readonly: true, create: false })
	try {
		const mode = database.prepare('PRAGMA journal_mode').get().journal_mode
		const rows = database.prepare(
			"select name from sqlite_master where type = 'table' and name not like 'sqlite_%' order by name",
		).all().map(({ name }) => [name, database.prepare(`select count(*) as total from ${quote(name)}`).get().total])
		return { mode, rows }
	} finally {
		database.close()
	}
}

const [sourcePath, copyPath] = app.argv
if (!sourcePath || !copyPath || app.argv.length !== 2) throw new Error('usage: backup-inspect <source> <copy>')
const source = inspect(sourcePath)
const copy = inspect(copyPath)
if (source.mode !== 'wal') throw new Error(`source journal mode is ${source.mode}, expected wal`)
if (copy.mode !== 'delete') throw new Error(`copy journal mode is ${copy.mode}, expected delete`)
if (JSON.stringify(source.rows) !== JSON.stringify(copy.rows)) throw new Error('source and copy row counts differ')
if (!copy.rows.length) throw new Error('copy contains no user tables')
console.log(`backup_inspect\tok\t${copy.rows.length}`)
