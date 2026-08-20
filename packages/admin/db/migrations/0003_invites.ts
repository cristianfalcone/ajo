import { sql, type Kysely } from 'ajo-kit/database'

// The invitation mechanics moved into the auth package (its `invites` table,
// plugin migration 0004): pending admin invitations move with them — the
// token protocol and stored hashes are identical, so an outstanding claim
// link keeps working across the move. The legacy rows never carried an email
// or an inviter, and the legacy `created` column has no successor.
export async function up(db: Kysely<any>): Promise<void> {

	await db
		.insertInto('invites')
		.columns(['id', 'email', 'name', 'role', 'team', 'inviter', 'expiry', 'accepted', 'acceptor', 'revoked'])
		.expression(eb => eb
			.selectFrom('invitations')
			.select([
				'id',
				sql`null`.as('email'),
				'name',
				'role',
				'team',
				sql`null`.as('inviter'),
				'expiry',
				'accepted',
				'acceptor',
				'revoked',
			]))
		.execute()

	await db.schema.dropTable('invitations').execute()
}

export async function down(db: Kysely<any>): Promise<void> {

	await db.schema
		.createTable('invitations')
		.addColumn('id', 'text', c => c.primaryKey())
		.addColumn('role', 'text', c => c.notNull())
		.addColumn('name', 'text', c => c.notNull().defaultTo(''))
		.addColumn('team', 'integer')
		.addColumn('expiry', 'text', c => c.notNull())
		.addColumn('created', 'text', c => c.defaultTo(sql`CURRENT_TIMESTAMP`))
		.addColumn('accepted', 'text')
		.addColumn('acceptor', 'integer')
		.addColumn('revoked', 'text')
		.execute()

	await db
		.insertInto('invitations')
		.columns(['id', 'role', 'name', 'team', 'expiry', 'accepted', 'acceptor', 'revoked'])
		.expression(eb => eb
			.selectFrom('invites')
			.select(['id', 'role', 'name', 'team', 'expiry', 'accepted', 'acceptor', 'revoked']))
		.execute()

	await db.deleteFrom('invites').execute()
}
