// Test-only authentication bridge for the engine function harness.
//
// The production claim is WebAuthn-only, so a headless POSIX client cannot
// complete navigator.credentials.create(). This one-shot artifact runs after
// the admin has migrated its database, inserts an Owner and a normal hashed
// session row through the same runtime primitives, then exits.

import app from 'runtime:app'
import { sha256 } from 'runtime:crypto'
import open from 'runtime:sqlite'

const plain = 'ajo-admin-engine-function-session-test-only-v1'
const user = 4242
const now = new Date().toISOString()
const expiry = new Date(Date.now() + 24 * 60 * 60 * 1000).toISOString()
const database = open(`${app.data}/admin.sqlite`, { create: false })

database.exec('BEGIN IMMEDIATE')
try {
	const role = database.prepare('SELECT id FROM roles WHERE name = ?1').get(['owner'])
	if (!role) throw new Error('owner role is missing after migrations')

	database.prepare(
		'INSERT INTO users(id, name, email, password, verified) VALUES(?1, ?2, ?3, NULL, ?4)',
	).run([user, 'Engine Function Owner', 'owner@engine-function.test', now])
	database.prepare('INSERT INTO members(user, role) VALUES(?1, ?2)').run([user, role.id])
	database.prepare(
		'INSERT INTO sessions(id, user, expiry, ip, agent, last) VALUES(?1, ?2, ?3, ?4, ?5, ?6)',
	).run([
		sha256(plain).toHex(),
		user,
		expiry,
		'127.0.0.1',
		'admin-engine-function-harness',
		now,
	])
	database.exec('COMMIT')
} catch (error) {
	try { database.exec('ROLLBACK') } catch {}
	throw error
} finally {
	database.close()
}

console.log(`admin_session_ready\t${plain}`)
