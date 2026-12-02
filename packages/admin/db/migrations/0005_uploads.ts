import { sql, type Kysely } from 'ajo-kit/database'

export async function up(db: Kysely<any>): Promise<void> {
	// No account/token cascade: deleting credentials must not forget live spool files.
	await db.schema.createTable('uploads')
		.addColumn('id', 'text', column => column.primaryKey())
		.addColumn('user', 'integer', column => column.notNull())
		.addColumn('token', 'text', column => column.notNull())
		.addColumn('target', 'text', column => column.notNull())
		.addColumn('size', 'integer', column => column.notNull())
		.addColumn('sha256', 'text', column => column.notNull())
		.addColumn('offset', 'integer', column => column.notNull())
		.addColumn('state', 'text', column => column.notNull())
		.addColumn('created', 'integer', column => column.notNull())
		.addColumn('expiry', 'integer', column => column.notNull())
		.addCheckConstraint('uploads_size', sql`size > 0 and offset >= 0 and offset <= size`)
		.addCheckConstraint('uploads_state', sql`state in ('receiving', 'ready', 'deleting')`)
		.execute()
}

export async function down(db: Kysely<any>): Promise<void> {
	if (await db.selectFrom('uploads').select('id').limit(1).executeTakeFirst()) throw new Error('Cancel retained uploads before rolling back their metadata')
	await db.schema.dropTable('uploads').execute()
}
