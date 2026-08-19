// Accounts and invitations, and the two writes People allows: mint an
// invitation, revoke a pending one. The plaintext token crosses the wire
// exactly once — as the invite action's own response. The loader never
// returns it and the row never held it; what the table lists is the hash,
// which is an identity, not a credential.

import { team } from 'ajo-kit-auth'
import type { ActionContext, Head, Request, Response } from 'ajo-kit'
import { Failure } from 'ajo-kit'
import { maxLength, minLength, number, object, optional, parse, pipe, string, transform, trim } from 'ajo-kit/validate'
import { db } from '../../data'
import * as invite from '../../invite'

// A team id from the wire must be a positive integer before it ever meets
// the database — a float or a negative is a malformed request, not a lookup.
const identifier = pipe(number(), transform(value => {
	if (!Number.isInteger(value) || value < 1) throw new Failure(400, 'Unknown team')
	return value
}))

const Invite = object({
	name: optional(pipe(string(), trim(), maxLength(128)), ''),
	role: pipe(string(), trim(), maxLength(32)),
	team: optional(identifier),
})

const Revoke = object({
	id: pipe(string(), trim(), maxLength(64)),
})

const Name = object({
	name: pipe(string(), trim(), minLength(1), maxLength(64)),
})

const Subject = object({
	team: identifier,
	// The subject an admin claims here is always an App: the bare base name,
	// the same grammar port-claim mints, one label with interior hyphens.
	app: pipe(string(), trim(), maxLength(32)),
})

const APP = /^[a-z0-9](?:[a-z0-9-]{0,30}[a-z0-9])?$/

export type Person = {
	id: number
	name: string
	email: string
	role?: string
	passkeys: number
	created: string | null
}

export type Pending = {
	id: string
	role: string
	name: string
	team: number | null
	created: string | null
	expiry: string
}

export type Crew = {
	id: number
	name: string
	created: string
	members: { user: number; name: string; email: string; role: string }[]
	claims: string[]
}

export async function head(): Promise<Head> {
	return { title: 'People' }
}

export async function page(req: Request) {
	req.track?.('people')

	const now = new Date().toISOString()
	const [users, memberships, scoped, credentials, invitations, teams] = await Promise.all([
		db().selectFrom('users').select(['id', 'name', 'email', 'created']).orderBy('created').execute(),
		db()
			.selectFrom('members')
			.innerJoin('roles', 'roles.id', 'members.role')
			.select(['members.user as user', 'roles.name as role'])
			.execute(),
		db()
			.selectFrom('teammates')
			.innerJoin('roles', 'roles.id', 'teammates.role')
			.select(['teammates.user as user', 'roles.name as role'])
			.execute(),
		db()
			.selectFrom('credentials')
			.select(({ fn }) => ['user', fn.count<number>('id').as('total')])
			.groupBy('user')
			.execute(),
		db()
			.selectFrom('invitations')
			.select(['id', 'role', 'name', 'team', 'created', 'expiry'])
			.where('accepted', 'is', null)
			.where('revoked', 'is', null)
			.where('expiry', '>=', now)
			.orderBy('created')
			.execute(),
		team.list(),
	])

	// A global membership names the account's role; an account attached only
	// through teams wears its team role — the attachment point is the scope,
	// and this column just says which role the person holds.
	const roles = new Map(scoped.map(m => [m.user, m.role]))
	for (const m of memberships) roles.set(m.user, m.role)
	const passkeys = new Map(credentials.map(c => [c.user, Number(c.total)]))

	const crews: Crew[] = await Promise.all(teams.map(async row => ({
		id: row.id,
		name: row.name,
		created: row.created,
		members: await team.members(row.id),
		claims: await team.claims(row.id),
	})))

	return {
		accounts: users.map((user): Person => ({
			id: user.id,
			name: user.name,
			email: user.email,
			role: roles.get(user.id),
			passkeys: passkeys.get(user.id) ?? 0,
			created: user.created,
		})),
		invitations: invitations satisfies Pending[],
		teams: crews,
	}
}

export const actions = {

	invite: async (req: Request, _res: Response, context: ActionContext) => {
		const input = parse(Invite, req.body)

		// Data decides, not an enum in this file: a role the database does not
		// hold cannot be invited into existence through a request body.
		const role = await db()
			.selectFrom('roles')
			.select('name')
			.where('name', '=', input.role)
			.executeTakeFirst()

		if (!role) throw new Failure(400, 'Unknown role')

		// A developer exists only inside a team — the team is what bounds the
		// account to its Apps. An owner is global and carries none.
		if (role.name === 'developer' && input.team === undefined) {
			throw new Failure(400, 'A developer invitation needs a team')
		}
		if (input.team !== undefined && !(await team.get(input.team))) {
			throw new Failure(400, 'Unknown team')
		}

		const token = await invite.create({ role: role.name, name: input.name, team: input.team })
		context.emit('people')

		return { token }
	},

	revoke: async (req: Request, _res: Response, context: ActionContext) => {
		const input = parse(Revoke, req.body)

		await invite.revoke(input.id)
		context.emit('people')

		return {}
	},

	// Team lifecycle, behind the same people:manage ware as everything here.
	// Claiming takes the App's base name and stores the subject the guards
	// check; releasing is its exact inverse.

	create: async (req: Request, _res: Response, context: ActionContext) => {
		const input = parse(Name, req.body)

		try {
			const id = await team.create(input.name)
			context.emit('people')
			return { id }
		} catch (error) {
			if (/unique/i.test(String(error))) throw new Failure(400, 'A team of that name exists')
			throw error
		}
	},

	claim: async (req: Request, _res: Response, context: ActionContext) => {
		const input = parse(Subject, req.body)

		if (!APP.test(input.app)) throw new Failure(400, 'Invalid app name')
		if (!(await team.get(input.team))) throw new Failure(400, 'Unknown team')

		await team.claim(input.team, `app:${input.app}`)
		context.emit('people')

		return {}
	},

	release: async (req: Request, _res: Response, context: ActionContext) => {
		const input = parse(Subject, req.body)

		if (!APP.test(input.app)) throw new Failure(400, 'Invalid app name')

		await team.release(input.team, `app:${input.app}`)
		context.emit('people')

		return {}
	},
}
