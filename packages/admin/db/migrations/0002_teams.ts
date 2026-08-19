import { type Kysely } from 'ajo-kit/database'

export async function up(db: Kysely<any>): Promise<void> {

	// Per-App scoping exists now: the developer bundle names what a developer
	// can do, and WHERE it applies comes from the attachment point — a global
	// members row grants it everywhere, a teammates row grants it only for the
	// Apps the team claims. Developers are attached through teams exclusively,
	// so the bundle gaining substance widens nothing globally.
	await db
		.updateTable('roles')
		.set({ abilities: '["apps:operate"]' })
		.where('name', '=', 'developer')
		.execute()

	// A developer invitation names the team the account joins on acceptance.
	// Owner invitations carry none and keep granting globally.
	await db.schema
		.alterTable('invitations')
		.addColumn('team', 'integer', c => c.references('teams.id'))
		.execute()
}

export async function down(db: Kysely<any>): Promise<void> {
	await db.schema.alterTable('invitations').dropColumn('team').execute()
	await db
		.updateTable('roles')
		.set({ abilities: '[]' })
		.where('name', '=', 'developer')
		.execute()
}
