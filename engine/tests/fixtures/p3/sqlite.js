import app from 'runtime:app'
import open from 'runtime:sqlite'

const path = app.data + '/sqlite.db'
if (app.argv[0] === 'verify') {
	const file = open(path, { create: false })
	const row = file.prepare('SELECT count(*) AS count FROM durable').get()
	console.log('persist', row.count === 1)
	file.close()
} else {
	const memory = open(':memory:')
	memory.exec('CREATE TABLE item(id INTEGER PRIMARY KEY, name TEXT UNIQUE, amount REAL, blob BLOB)')
	const insert = memory.prepare('INSERT INTO item VALUES(?1, ?2, ?3, ?4)')
	let result = insert.run([1, 'one', 1.5, new Uint8Array([1, 2, 255])])
	console.log('1', insert.reader === false, result.changes === 1, result.lastInsertRowid === 1)
	result = memory.prepare('INSERT INTO item VALUES(:id, :name, :amount, :blob)').run({ id: 9007199254740993n, name: 'large', amount: 2, blob: new Uint8Array(0) })
	console.log('2', result.changes === 1, result.lastInsertRowid === 9007199254740993n)
	memory.exec('BEGIN; INSERT INTO item VALUES(3, \'three\', 3, NULL); COMMIT')
	const rows = memory.prepare('SELECT id, name FROM item ORDER BY id').all()
	console.log('3', rows.length === 3, typeof rows[2].id === 'bigint')
	const row = memory.prepare('SELECT amount, blob FROM item WHERE name = :name').get({ name: 'one' })
	console.log('4', row.amount === 1.5, [...row.blob].join(',') === '1,2,255')
	const statement = memory.prepare('SELECT name FROM item ORDER BY id')
	console.log('5', statement.reader === true)
	const names = []
	for (const item of statement.iterate()) names.push(item.name)
	console.log('6', names.join(',') === 'one,three,large')
	console.log('7', statement.get().name === 'one')
	try {
		memory.prepare('INSERT INTO item VALUES(4, \'one\', 0, NULL)').run()
	} catch (error) {
		console.log('8', error instanceof Error, error.code === 19)
	}
	memory.close()
	const file = open(path)
	file.exec('CREATE TABLE durable(value TEXT); INSERT INTO durable VALUES(\'kept\')')
	console.log('9', file.prepare('PRAGMA journal_mode').get().journal_mode === 'wal')
	file.close()
}
