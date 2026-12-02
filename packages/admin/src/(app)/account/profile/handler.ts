import type { ActionContext, Head, Request, Response } from 'ajo-kit'
import { maxLength, object, optional, parse, pipe, string, trim } from 'ajo-kit/validate'
import { db } from '../../../data'

const Name = object({ name: optional(pipe(string(), trim(), maxLength(128)), '') })
export type ProfileData = { user: { name: string; email: string; roles: string[] } }

export async function head(): Promise<Head> { return { title: 'Profile' } }

export async function page(req: Request): Promise<ProfileData> {
	const user = req.user!.id
	req.track?.([`profile:${user}`, `user:${user}`])
	const account = await db().selectFrom('users').select(['name', 'email']).where('id', '=', user).executeTakeFirstOrThrow()
	const identity = req.user as typeof req.user & { roles?: string[] }
	return { user: { name: account.name, email: account.email, roles: identity.roles ?? [] } }
}

export const actions = {
	name: async (req: Request, _res: Response, context: ActionContext) => {
		const user = req.user!.id
		const input = parse(Name, req.body)
		await db().updateTable('users').set({ name: input.name, updated: new Date().toISOString() }).where('id', '=', user).execute()
		context.emit([`profile:${user}`, `user:${user}`, 'people'])
		return { success: true, name: input.name }
	},
}
