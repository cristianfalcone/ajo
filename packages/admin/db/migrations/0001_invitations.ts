import { sql, type Kysely } from 'ajo-kit/database'

export async function up(db: Kysely<any>): Promise<void> {

	// Single-use invitations: the primary key is the sha256 hex of the token,
	// so the table never holds anything a leak could redeem. Accepted and
	// revoked rows stay as audit; `acceptor` survives a user deletion as null
	// rather than deleting the audit row with the account.
	await db.schema
		.createTable('invitations')
		.addColumn('id', 'text', c => c.primaryKey())
		.addColumn('role', 'text', c => c.notNull())
		.addColumn('name', 'text', c => c.notNull().defaultTo(''))
		.addColumn('expiry', 'text', c => c.notNull())
		.addColumn('created', 'text', c => c.defaultTo(sql`CURRENT_TIMESTAMP`))
		.addColumn('accepted', 'text')
		.addColumn('acceptor', 'integer', c => c.references('users.id').onDelete('set null'))
		.addColumn('revoked', 'text')
		.execute()

	// The two panel roles are this App's domain vocabulary — the auth baseline
	// owns the tables, the App owns the rows. Developer abilities stay empty
	// until per-App scoping exists; nothing grants against them yet.
	await db
		.insertInto('roles')
		.values([
			{ name: 'owner', abilities: '["*"]' },
			{ name: 'developer', abilities: '[]' },
		])
		.onConflict(oc => oc.column('name').doNothing())
		.execute()
}

export async function down(db: Kysely<any>): Promise<void> {
	await db.deleteFrom('roles').where('name', 'in', ['owner', 'developer']).execute()
	await db.schema.dropTable('invitations').execute()
}
