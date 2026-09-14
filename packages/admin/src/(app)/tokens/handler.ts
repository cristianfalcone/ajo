import * as auth from 'ajo-kit-auth'
import { Failure, type ActionContext, type Head, type Request, type Response } from 'ajo-kit'
import { maxLength, minLength, object, parse, pipe, string, trim } from 'ajo-kit/validate'
import { env, readText } from 'ajo-admin-host'
import { parseAppsState } from '../../apps'
import { baseOf } from '../../group'

const APP = /^[a-z0-9](?:[a-z0-9-]{0,30}[a-z0-9])?$/
const Create = object({
	name: pipe(string(), trim(), minLength(1), maxLength(64)),
	app: pipe(string(), trim(), minLength(1), maxLength(32)),
})
const Revoke = object({ id: pipe(string(), minLength(64), maxLength(64)) })

/** Token management belongs to the account's browser session, never a bearer. */
export const browser = (req: Request) => {
	auth.authorize(req)
	if (!req.session || req.token || /^Bearer\s/i.test(req.headers.authorization ?? '')) {
		throw new Failure(403, 'Use your browser session to manage tokens')
	}
	return req.user!.id
}

export type Data = {
	apps: string[]
	tokens: { id: string; name: string; subject: string | null; created: string; last: string | null; expiry: string | null }[]
}

export async function head(): Promise<Head> {
	return { title: 'Tokens' }
}

export async function page(req: Request): Promise<Data> {
	const user = browser(req)
	req.track?.(`tokens:${user}`)
	req.track?.('people')
	req.track?.('host')
	const apps = new Set<string>()
	if (auth.can(req.user!.abilities, 'apps:deploy')) {
		// The inventory supplies suggestions; a global account may also name
		// a new App for its first deployment.
		let text: string | undefined
		try { text = readText(env.get('AJO_APPS_FILE') ?? '/ajo/state/apps/apps.tsv') }
		catch { /* The projection can be absent during initial setup. */ }
		const record = text === undefined ? undefined : parseAppsState(text)
		if (record?.kind === 'ok') {
			for (const row of record.record.apps) {
				const app = baseOf(row.name)
				if (APP.test(app)) apps.add(app)
			}
		}
	}
	for (const subject of await auth.team.subjects(user)) {
		if (!subject.startsWith('app:')) continue
		const app = subject.slice(4)
		if (APP.test(app) && auth.can(await auth.account.scoped(user, subject), 'apps:deploy')) apps.add(app)
	}
	return {
		apps: [...apps].sort(),
		tokens: (await auth.token.list(user)).map(({ id, name, subject, created, last, expiry }) => ({ id, name, subject, created, last, expiry })),
	}
}

export const actions = {
	create: async (req: Request, _res: Response, context: ActionContext) => {
		const user = browser(req)
		const input = parse(Create, req.body)
		if (!APP.test(input.app)) throw new Failure(400, 'Use the App base name without an environment')
		const subject = `app:${input.app}`
		await auth.admit(req, subject, 'apps:deploy')
		const token = await auth.token.create(user, input.name, ['apps:deploy'], { subject })
		context.emit(`tokens:${user}`)
		return { token }
	},

	revoke: async (req: Request, _res: Response, context: ActionContext) => {
		const user = browser(req)
		const { id } = parse(Revoke, req.body)
		if (!/^[a-f0-9]{64}$/.test(id)) throw new Failure(400, 'Invalid token id')
		if (!(await auth.token.revoke(user, id))) throw new Failure(404, 'No such token')
		context.emit(`tokens:${user}`)
		return {}
	},
}
