import type { Kysely } from 'ajo-kit/database'

const grant = async (db: Kysely<any>, enabled: boolean) => {
	const role = await db.selectFrom('roles').select(['id', 'abilities']).where('name', '=', 'developer').executeTakeFirst()
	if (!role) return
	const abilities: unknown = JSON.parse(role.abilities)
	if (!Array.isArray(abilities) || abilities.some(ability => typeof ability !== 'string')) {
		throw new Error('Invalid developer abilities')
	}
	const next = enabled
		? [...new Set([...abilities, 'apps:deploy'])]
		: abilities.filter(ability => ability !== 'apps:deploy')
	await db.updateTable('roles').set({ abilities: JSON.stringify(next) }).where('id', '=', role.id).execute()
}

export async function up(db: Kysely<any>): Promise<void> {
	await grant(db, true)
}

export async function down(db: Kysely<any>): Promise<void> {
	await grant(db, false)
}
