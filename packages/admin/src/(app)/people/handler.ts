// Accounts and invitations, and the two writes People allows: mint an
// invitation, revoke a pending one. The plaintext token crosses the wire
// exactly once — as the invite action's own response. The loader never
// returns it and the row never held it; what the table lists is the hash,
// which is an identity, not a credential.

import type { ActionContext, Head, Request, Response } from 'ajo-kit'
import { Failure } from 'ajo-kit'
import { maxLength, object, optional, parse, pipe, string, trim } from 'ajo-kit/validate'
import { db } from '../../data'
import * as invite from '../../invite'

const Invite = object({
	name: optional(pipe(string(), trim(), maxLength(128)), ''),
	role: pipe(string(), trim(), maxLength(32)),
})

const Revoke = object({
	id: pipe(string(), trim(), maxLength(64)),
})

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
	created: string | null
	expiry: string
}

export async function head(): Promise<Head> {
	return { title: 'People' }
}

export async function page(req: Request) {
	req.track?.('people')

	const now = new Date().toISOString()
	const [users, memberships, credentials, invitations] = await Promise.all([
		db().selectFrom('users').select(['id', 'name', 'email', 'created']).orderBy('created').execute(),
		db()
			.selectFrom('members')
			.innerJoin('roles', 'roles.id', 'members.role')
			.select(['members.user as user', 'roles.name as role'])
			.execute(),
		db()
			.selectFrom('credentials')
			.select(({ fn }) => ['user', fn.count<number>('id').as('total')])
			.groupBy('user')
			.execute(),
		db()
			.selectFrom('invitations')
			.select(['id', 'role', 'name', 'created', 'expiry'])
			.where('accepted', 'is', null)
			.where('revoked', 'is', null)
			.where('expiry', '>=', now)
			.orderBy('created')
			.execute(),
	])

	const roles = new Map(memberships.map(m => [m.user, m.role]))
	const passkeys = new Map(credentials.map(c => [c.user, Number(c.total)]))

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

		const token = await invite.create({ role: role.name, name: input.name })
		context.emit('people')

		return { token }
	},

	revoke: async (req: Request, _res: Response, context: ActionContext) => {
		const input = parse(Revoke, req.body)

		await invite.revoke(input.id)
		context.emit('people')

		return {}
	},
}
