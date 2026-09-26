import type { Kysely } from 'ajo-kit/database'

// The two panel roles are this App's domain vocabulary: the auth baseline owns
// the tables, the App owns the rows. A developer's abilities apply where the
// account is attached: a global members row grants them everywhere, a
// teammates row only for the Apps its team claims.
export async function up(db: Kysely<any>): Promise<void> {
	await db
		.insertInto('roles')
		.values([
			{ name: 'owner', abilities: '["*"]' },
			{ name: 'developer', abilities: '["apps:operate","apps:deploy"]' },
		])
		.onConflict(oc => oc.column('name').doNothing())
		.execute()
}

export async function down(db: Kysely<any>): Promise<void> {
	await db.deleteFrom('roles').where('name', 'in', ['owner', 'developer']).execute()
}
