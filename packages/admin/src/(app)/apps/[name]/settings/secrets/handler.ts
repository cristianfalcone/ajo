import type { Head, Request } from 'ajo-kit'
import { Failure } from 'ajo-kit'
import { parseAppsState } from '../../../../../apps'
import * as config from '../../../../../env'
import { APPS, load } from '../../../../../files'
import type { Read, Receipt } from '../../../../../hostops'

/**
 * `locked` lists the listed names the platform protects: shown, never offered
 * for editing. `deployed` is whether a container runs the App, undefined when
 * the Apps projection cannot say: before its first deployment the host stores
 * the secrets for it.
 */
export type SecretsData = { target: string; available: boolean; deployed?: boolean; view: Read<config.View>; locked: string[]; attempt?: string; result?: Read<Receipt> }

export const page = (req: Request): SecretsData => {
	const app = req.params.name!
	config.observe(app)
	req.track?.(`app-config:${app}`)
	const attempt = req.query?.id
	if (req.query?.app !== undefined && req.query.app !== app) throw new Failure(400, 'Configuration attempt belongs to another App')
	if (attempt !== undefined && !config.id(attempt)) throw new Failure(400, 'Invalid configuration attempt')
	const view = config.view(app)
	const locked = view.kind === 'ok' ? view.record.names.filter(name => !config.name(name)) : []
	const apps = load(APPS, parseAppsState)
	const deployed = apps.kind === 'ok' ? apps.record.rows.some(row => row.name === app) : undefined
	return { target: app, available: config.available(), deployed, view, locked, ...(typeof attempt === 'string' && { attempt, result: config.result(attempt, app) }) }
}

export const head = (req: Request): Head => ({ title: `${req.params.name} - Secrets` })

export const actions = {
	save: (req: Request) => {
		const app = req.params.name!
		const body = req.body ?? {}
		if (body.app !== undefined && body.app !== app) throw new Failure(400, 'Configuration change belongs to another App')
		// An App nobody configured or deployed has no view yet: its request names no revision.
		const current = config.view(app)
		if (current.kind === 'invalid' || (current.kind === 'ok' && !current.record.applied)) throw new Failure(409, 'Configuration is not verified as applied')
		if (body.revision !== (current.kind === 'ok' ? current.record.revision : '')) throw new Failure(409, 'Configuration changed before application')
		if (!config.id(body.id) || !Array.isArray(body.set) || !Array.isArray(body.remove)) throw new Failure(400, 'Invalid configuration change')
		const set = body.set.map((row: unknown) => {
			if (!row || typeof row !== 'object') throw new Failure(400, 'Invalid configuration change')
			const value = row as Record<string, unknown>
			return { name: value.name, value: value.value }
		}) as config.Change[]
		const remove = [...body.remove] as string[]
		const now = Math.floor(Date.now() / 1000)
		const request: config.RequestData = { actor: String(req.user!.id), deadline: now + 120, id: body.id, remove, revision: body.revision, schema: 'ajo.env.request/v1', set, target: app }
		try { config.dispatch(request) }
		catch (error) {
			if (error instanceof TypeError || error instanceof RangeError) throw new Failure(400, 'Invalid configuration change')
			throw new Failure(503, 'Configuration request was not confirmed sent. Observe this attempt before retrying.')
		}
		return { redirect: `/apps/${app}/settings/secrets?id=${request.id}` }
	},
}
