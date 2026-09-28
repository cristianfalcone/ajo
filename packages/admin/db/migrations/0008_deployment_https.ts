import type { Kysely } from 'ajo-kit/database'

export async function up(db: Kysely<any>): Promise<void> {
	// A successful host receipt carries the App's HTTPS state; every other row keeps it empty.
	await db.schema.alterTable('deployments').addColumn('https', 'text', column => column.notNull().defaultTo('')).execute()
}

export async function down(db: Kysely<any>): Promise<void> {
	await db.schema.alterTable('deployments').dropColumn('https').execute()
}
