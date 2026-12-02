import { sql, type Kysely } from 'ajo-kit/database'

export async function up(db: Kysely<any>): Promise<void> {
	// Independent ownership survives source cleanup and credential deletion.
	await db.schema.createTable('deployments')
		.addColumn('id', 'text', column => column.primaryKey())
		.addColumn('user', 'integer', column => column.notNull())
		.addColumn('token', 'text', column => column.notNull())
		.addColumn('target', 'text', column => column.notNull())
		.addColumn('size', 'integer', column => column.notNull())
		.addColumn('sha256', 'text', column => column.notNull())
		.addColumn('created', 'integer', column => column.notNull())
		.addColumn('deadline', 'integer', column => column.notNull())
		.addColumn('state', 'text', column => column.notNull())
		.addColumn('detail', 'text', column => column.notNull())
		.addColumn('version', 'text', column => column.notNull())
		.addColumn('finished', 'integer', column => column.notNull())
		.addCheckConstraint('deployments_state', sql`state in ('submitted', 'running', 'succeeded', 'failed', 'refused', 'interrupted')`)
		.addCheckConstraint('deployments_finished', sql`(state in ('submitted', 'running') and finished = 0) or (state not in ('submitted', 'running') and finished > 0)`)
		.execute()
}

export async function down(db: Kysely<any>): Promise<void> {
	if (await db.selectFrom('deployments').select('id').where('state', 'in', ['submitted', 'running']).limit(1).executeTakeFirst()) {
		throw new Error('Resolve pending deployments before rolling back their metadata')
	}
	await db.schema.dropTable('deployments').execute()
}
