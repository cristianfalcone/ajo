// The admin's consumption of the auth package's invitations: the bootstrap
// mints through it, the project migrations seed the roles it grants, and a
// team invitation attaches through the team. The invitation mechanics
// themselves are the package's own suite.

import { expect, test, vi } from 'vitest'
import * as teams from '../db/migrations/0002_teams'
import * as invites from '../db/migrations/0003_invites'
import * as deploy from '../db/migrations/0004_deploy'
import { setup } from './helpers'

const db = await setup()
const { invite, team } = await import('ajo-kit-auth')
const wares = await import('../src/wares')

test('bootstrap mints one live Owner invitation and is idempotent', async () => {
	const output = vi.spyOn(console, 'log').mockImplementation(() => undefined)
	const config = { database: ':memory:', host: '127.0.0.1', port: 8080 }

	await wares.bootstrap({ db: db(), config })
	await wares.bootstrap({ db: db(), config })

	const pending = await db()
		.selectFrom('invites')
		.select(['role', 'accepted', 'revoked'])
		.where('role', '=', 'owner')
		.execute()

	expect(pending).toEqual([{ role: 'owner', accepted: null, revoked: null }])
	expect(output).toHaveBeenCalledTimes(1)
	expect(output.mock.calls[0]?.[0]).toMatch(/^ajo_admin_bootstrap_invite\t\/claim\/ajoinv_/)
	output.mockRestore()
})

// Fresh and existing databases end with the same roles: 0001 seeds them in
// their final form and 0002-0004 only keep the migration history, so an
// existing database that replays nothing new keeps its rows. The developer
// seed is a grant: it must stay exactly operate and deploy.
test('migrations seed exactly the owner and developer roles, and the history modules change nothing', async () => {
	const roles = () => db().selectFrom('roles').select(['name', 'abilities']).where('name', 'in', ['owner', 'developer']).orderBy('name').execute()
	const seeded = [
		{ name: 'developer', abilities: '["apps:operate","apps:deploy"]' },
		{ name: 'owner', abilities: '["*"]' },
	]
	expect(await roles()).toEqual(seeded)

	for (const migration of [teams, invites, deploy]) await migration.up()
	expect(await roles()).toEqual(seeded)
})

// The attachment point is the scope: a team invitation joins the acceptor to
// the team with the invited role and grants nothing globally; a global one
// keeps landing in members. The auth guards read authority from where the
// row lives, so a swapped attachment would silently widen or void a grant.
test('accepting a team invitation attaches through the team, never globally', async () => {
	const crew = await team.create('invited-crew')
	const token = await invite.create({ role: 'developer', team: crew })

	const user = await invite.accept(token, { name: 'Scoped Dev', email: 'scoped@invite.dev' })
	expect(user).not.toBeNull()

	const membership = await db()
		.selectFrom('members')
		.select(['role'])
		.where('user', '=', user!)
		.execute()
	expect(membership).toEqual([])

	const teammates = await team.members(crew)
	expect(teammates).toHaveLength(1)
	expect(teammates[0]).toMatchObject({ user: user!, email: 'scoped@invite.dev', role: 'developer' })
})
