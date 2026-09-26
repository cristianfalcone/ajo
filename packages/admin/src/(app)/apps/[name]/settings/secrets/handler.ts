import type { Head, Request } from 'ajo-kit'
import { Failure } from 'ajo-kit'
import * as config from '../../../../../env'
import { target } from '../handler'

/** `locked` lists the listed names the platform protects: shown, never offered for editing. */
export type SecretsData = { target: string; available: boolean; view: config.Read<config.View>; locked: string[]; attempt?: string; result?: config.Read<config.Result> }

export const page = (req: Request): SecretsData => {
	const app = target(req)
	config.observe(app)
	req.track?.(`app-config:${app}`)
	const attempt = req.query?.id
	if (req.query?.app !== undefined && req.query.app !== app) throw new Failure(400, 'Configuration attempt belongs to another App')
	if (attempt !== undefined && !config.id(attempt)) throw new Failure(400, 'Invalid configuration attempt')
	const view = config.view(app)
	const locked = view.kind === 'ok' ? view.record.names.filter(name => !config.name(name)) : []
	return { target: app, available: config.available(), view, locked, ...(typeof attempt === 'string' && { attempt, result: config.result(attempt, app) }) }
}

export const head = (req: Request): Head => ({ title: `${target(req)} - Secrets` })

export const actions = {
	save: (req: Request) => {
		const app = target(req)
		const body = req.body ?? {}
		if (body.app !== undefined && body.app !== app) throw new Failure(400, 'Configuration change belongs to another App')
		const current = config.view(app)
		if (current.kind !== 'ok' || !current.record.applied) throw new Failure(409, 'Configuration is not verified as applied')
		if (body.revision !== current.record.revision) throw new Failure(409, 'Configuration changed before application')
		if (!config.id(body.id) || !Array.isArray(body.set) || !Array.isArray(body.remove)) throw new Failure(400, 'Invalid configuration change')
		const set = body.set.map((row: unknown) => {
			if (!row || typeof row !== 'object') throw new Failure(400, 'Invalid configuration change')
			const value = row as Record<string, unknown>
			return { name: value.name, value: value.value }
		}) as config.Change[]
		const remove = [...body.remove] as string[]
		const resulting = new Set(current.record.names.filter(name => !remove.includes(name)))
		for (const row of set) resulting.add(row.name)
		if (resulting.size > 64) throw new Failure(400, 'Invalid configuration change')
		const now = Math.floor(Date.now() / 1000)
		const request: config.RequestData = { actor: String(req.user!.id), deadline: now + 120, id: body.id, remove, revision: body.revision, schema: 'ajo.env.request/v1', set, target: app }
		target(req)
		try { config.dispatch(request, now) }
		catch (error) {
			if (error instanceof TypeError || error instanceof RangeError) throw new Failure(400, 'Invalid configuration change')
			throw new Failure(503, 'Configuration request was not confirmed sent. Observe this attempt before retrying.')
		}
		return { redirect: `/apps/${app}/settings/secrets?id=${request.id}` }
	},
}
