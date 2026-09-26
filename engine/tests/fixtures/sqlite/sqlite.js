import app from 'runtime:app'
import open, { backup } from 'runtime:sqlite'

const path = app.data + '/sqlite.db'
if (app.argv[0] === 'verify') {
	const file = open(path, { create: false })
	const row = file.prepare('SELECT count(*) AS count FROM durable').get()
	console.log('persist', row.count === 1)
	file.close()
} else if (app.argv[0] === 'concurrent-seed') {
	const file = open(app.data + '/concurrent.db')
	file.exec('CREATE TABLE state(value INTEGER NOT NULL); INSERT INTO state VALUES(0); CREATE TABLE events(value INTEGER PRIMARY KEY); INSERT INTO events VALUES(0); CREATE TABLE payload(data BLOB NOT NULL); INSERT INTO payload VALUES(zeroblob(20971520))')
	file.close()
	console.log('seed true')
} else if (app.argv[0] === 'concurrent-writer') {
	const file = open(app.data + '/concurrent.db')
	let value = 1
	file.exec('BEGIN IMMEDIATE; UPDATE state SET value=1; INSERT INTO events VALUES(1); COMMIT')
	console.log('writer-ready')
	await new Promise((resolve, reject) => {
		const timer = setInterval(() => {
			try {
				value++
				file.exec(`BEGIN IMMEDIATE; UPDATE state SET value=${value}; INSERT INTO events VALUES(${value}); COMMIT`)
				if (value === 300) {
					clearInterval(timer)
					file.close()
					console.log('writer-done')
					resolve()
				}
			} catch (error) {
				clearInterval(timer)
				try { file.close() } catch {}
				reject(error)
			}
		}, 1)
	})
} else if (app.argv[0] === 'concurrent-backup') {
	const source = open(app.data + '/concurrent.db', { readonly: true, create: false })
	source.exec('BEGIN')
	const before = source.prepare('SELECT value FROM state').get().value
	backup(source, app.data + '/concurrent-copy.db')
	backup(source, app.data + '/concurrent-reference.db')
	source.exec('COMMIT')
	const after = source.prepare('SELECT value FROM state').get().value
	source.close()
	const copy = open(app.data + '/concurrent-copy.db', { readonly: true, create: false })
	const state = copy.prepare('SELECT value FROM state').get().value
	const events = copy.prepare('SELECT count(*) AS count, max(value) AS maximum FROM events').get()
	const integrity = copy.prepare('PRAGMA integrity_check').get().integrity_check
	const mode = copy.prepare('PRAGMA journal_mode').get().journal_mode
	console.log('concurrent', state === events.maximum && events.count === state + 1, integrity === 'ok', mode === 'delete', after > before)
	copy.close()
} else {
	const outside = app.argv[0]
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
	console.log('9', file.prepare('PRAGMA journal_mode').get().journal_mode === 'wal',
		file.prepare('PRAGMA synchronous').get().synchronous === 2)
	file.close()
	const source = open(app.data + '/stable.db')
	source.exec('PRAGMA journal_mode=DELETE; CREATE TABLE stable(value TEXT); INSERT INTO stable VALUES(\'same pages\')')
	const existingPath = app.data + '/existing-copy.db'
	let existingRejected = false
	try { backup(source, existingPath) } catch (error) {
		existingRejected = error instanceof Error && error.message.includes('already exists') && error.message.includes(existingPath)
	}
	backup(source, app.data + '/stable-copy.db')
	backup(source, app.data + '/stable-copy2.db')
	source.exec('BEGIN IMMEDIATE; INSERT INTO stable VALUES(\'uncommitted\')')
	let partialRejected = false
	try { backup(source, app.data + '/partial-copy.db') } catch (error) {
		partialRejected = error instanceof Error && (error.code === 5 || error.code === 6)
	}
	source.exec('ROLLBACK')
	source.close()
	const readonly = open(app.data + '/stable-copy.db', { readonly: true, create: false })
	let rejected = false
	try { readonly.exec('INSERT INTO stable VALUES(\'rejected\')') } catch { rejected = true }
	console.log('10', readonly.prepare('SELECT value FROM stable').get().value === 'same pages', rejected)
	readonly.close()
	console.log('11', existingRejected, partialRejected)
	let outsideOpenRejected = false
	try { open(outside + '/outside.db') } catch (error) {
		outsideOpenRejected = error instanceof ReferenceError &&
			error.message.includes('outside declared roots')
	}
	let symlinkOpenRejected = false
	try { open(app.data + '/outside-link/symlink.db') } catch (error) {
		symlinkOpenRejected = error instanceof Error &&
			error.message.includes('within declared roots')
	}
	let attachRejected = false
	const policyMemory = open(':memory:')
	let policyAllowed = true
	try {
		policyMemory.exec('PRAGMA foreign_keys=ON; PRAGMA journal_mode=MEMORY; PRAGMA busy_timeout=1000; PRAGMA synchronous=NORMAL; CREATE TABLE policy(id INTEGER PRIMARY KEY, value TEXT); CREATE INDEX policy_value ON policy(value); BEGIN; INSERT INTO policy VALUES(1, \'before\'); INSERT INTO policy VALUES(2, \'delete\'); SAVEPOINT nested; UPDATE policy SET value=\'temporary\' WHERE id=1; ROLLBACK TO nested; UPDATE policy SET value=\'after\' WHERE id=1; RELEASE nested; DELETE FROM policy WHERE id=2; COMMIT')
		const selected = policyMemory.prepare('SELECT value FROM policy WHERE id=1').get()
		const schema = policyMemory.prepare('PRAGMA schema_version').get().schema_version
		const data = policyMemory.prepare('PRAGMA data_version').get().data_version
		policyAllowed = selected.value === 'after' && Number.isInteger(schema) &&
			Number.isInteger(data)
	} catch {
		policyAllowed = false
	}
	try { policyMemory.exec(`ATTACH DATABASE '${outside}/attached.db' AS attached`) } catch (error) {
		attachRejected = error instanceof Error && error.code === 23 &&
			error.message.toLowerCase().includes('authoriz')
	}
	policyMemory.close()
	let outsideBackupRejected = false
	const backupSource = open(app.data + '/security.db')
	backupSource.exec('CREATE TABLE security(value INTEGER)')
	try { backup(backupSource, outside + '/outside-copy.db') } catch (error) {
		outsideBackupRejected = error instanceof ReferenceError &&
			error.message.includes('outside declared roots')
	}
	let vacuumRejected = false
	try { backupSource.exec(`VACUUM INTO '${outside}/vacuum.db'`) } catch (error) {
		vacuumRejected = error instanceof Error && error.code === 23 &&
			error.message.toLowerCase().includes('authoriz')
	}
	let vacuumAllowed = false
	try { backupSource.exec('VACUUM'); vacuumAllowed = true } catch {}
	const tempStore = backupSource.prepare('PRAGMA temp_store').get().temp_store === 2
	let tempStoreDenied = false
	try { backupSource.exec('PRAGMA temp_store=FILE') } catch (error) {
		tempStoreDenied = error instanceof Error && error.code === 23 &&
			error.message.toLowerCase().includes('authoriz')
	}
	backupSource.exec('CREATE TEMP TABLE scratch(value INTEGER); INSERT INTO scratch VALUES(41)')
	const tempUsable = backupSource.prepare('SELECT value FROM scratch').get().value === 41
	// A library built with TEMP_STORE=0 ignores temp_store and spills temp
	// tables and indexes to files outside every declared root.
	const tempInMemory = backupSource.prepare('SELECT sqlite_compileoption_used(\'TEMP_STORE=0\') AS used').get().used === 0
	backupSource.exec('CREATE TEMP TABLE spill AS WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i < 20000) SELECT i AS id, randomblob(200) AS value FROM n; CREATE INDEX temp.spill_value ON spill(value)')
	const tempSpilled = backupSource.prepare('SELECT count(*) AS count FROM (SELECT DISTINCT value FROM spill)').get().count === 20000
	backupSource.close()
	console.log('12', outsideOpenRejected, symlinkOpenRejected, attachRejected, outsideBackupRejected)
	console.log('13', vacuumRejected, vacuumAllowed)
	console.log('14', policyAllowed)
	console.log('15', tempStore, tempStoreDenied, tempUsable, tempInMemory, tempSpilled)
	const edge = open(':memory:')
	edge.exec('CREATE TABLE edge(id INTEGER PRIMARY KEY, name TEXT UNIQUE)')
	edge.prepare('INSERT INTO edge VALUES(1, \'one\')').run()
	const throws = (call, fragment) => {
		try { call() } catch (error) {
			return error instanceof Error && error.message.includes(fragment)
		}
		return false
	}
	const throwsExactly = (call, message) => {
		try { call() } catch (error) {
			return error instanceof Error && error.message.length > 0 && message.length > 0 &&
				error.message === message
		}
		return false
	}
	const victim = edge.prepare('SELECT ?1 AS value')
	const trap = []
	Object.defineProperty(trap, 0, { get() { victim.finalize(); return 1 } })
	console.log('16', throws(() => victim.run(trap), 'finalized during bind'))
	const walker = edge.prepare('SELECT id FROM edge')
	const iterator = walker.iterate()
	const first = iterator.next()
	walker.finalize()
	console.log('17', first.done === false,
		throwsExactly(() => iterator.next(), 'statement was finalized during iteration'))
	const real = edge.prepare('SELECT typeof(?1) AS kind, ?1 = 1e19 AS same').get([1e19])
	console.log('18', real.kind === 'real', real.same === 1)
	let extended = false
	try { edge.prepare('INSERT INTO edge VALUES(2, \'one\')').run() } catch (error) {
		extended = error.code === 19 && error.extendedCode === 2067
	}
	console.log('19', extended)
	const gone = edge.prepare('SELECT 1 AS one')
	gone.finalize()
	let plain = false
	try { gone.get() } catch (error) {
		plain = error.constructor === Error && error.message === 'statement is finalized'
	}
	console.log('20', plain)
	const returnedStatement = edge.prepare('SELECT id FROM edge')
	const returnedIterator = returnedStatement.iterate()
	const returnedFirst = returnedIterator.next()
	returnedStatement.finalize()
	const returned = returnedIterator.return()
	const returnedNext = returnedIterator.next()
	console.log('21', returnedFirst.done === false,
		returned.done === true && returned.value === undefined,
		returnedNext.done === true && returnedNext.value === undefined)
	edge.close()
	// The statement holds the last database reference, and finalize reports the
	// deferred foreign key failure of the autocommit it ends.
	let owner = open(app.data + '/finalize.db')
	owner.exec('PRAGMA foreign_keys=ON; CREATE TABLE p(id INTEGER PRIMARY KEY); CREATE TABLE c(id INTEGER PRIMARY KEY, p INTEGER REFERENCES p(id) DEFERRABLE INITIALLY DEFERRED)')
	const orphan = owner.prepare('INSERT INTO c(p) VALUES (9) RETURNING id')
	owner = null
	// A live iterator keeps the statement mid-run; a dropped one would reset it first.
	const pending = orphan.iterate()
	const inserted = pending.next()
	let deferred = false
	try { orphan.finalize() } catch (error) {
		deferred = error.code === 19 && error.extendedCode === 787 &&
			error.message === 'FOREIGN KEY constraint failed'
	}
	console.log('22', inserted.done === false, deferred)
	const version = open(':memory:')
	console.log('23', version.prepare('SELECT sqlite_version() AS version').get().version.startsWith('3.53.'))
	version.close()
}
