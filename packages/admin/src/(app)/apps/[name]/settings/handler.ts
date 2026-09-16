import { env, readText } from 'ajo-admin-host'
import { Failure, type Request } from 'ajo-kit'
import * as auth from 'ajo-kit-auth'
import { parseCertsState } from '../../../../certs'
import { domainApp } from '../../../../domains'
import { parseHostState, publicName } from '../../../../host'

const read = (path: string) => {
	try { return readText(path, { maxBytes: 16_384 }) } catch { return '' }
}

export const browser = (req: Request) => {
	auth.authorize(req, 'config:manage')
	if (!req.session || req.token || /^\s*Bearer(?:\s|$)/i.test(req.headers.authorization ?? ''))
		throw new Failure(403, 'Use your browser session to manage App settings')
}

export const target = (req: Request) => {
	browser(req)
	const name = String(req.params.name ?? '')
	if (!domainApp(name)) throw new Failure(404, 'No such App')
	return name
}

export type SettingsData = { name: string; path: string; url?: string; serving?: boolean }

export const settings = (req: Request): SettingsData => {
	const name = target(req)
	req.track?.('host')
	const host = parseHostState(read(env.get('AJO_STATE_FILE') ?? '/ajo/state/host.tsv'))
	const site = host.kind === 'ok' ? publicName(host.record.hostname) : undefined
	const url = site ? `https://${name}.${site}` : undefined
	if (!url) return { name, path: req.path }
	const certs = parseCertsState(read(env.get('AJO_CERTS_FILE') ?? '/ajo/state/certs/certs.tsv'))
	const hostname = url.slice('https://'.length)
	return { name, path: req.path, url, serving: certs.kind === 'ok' && certs.record.certs.some(row => row.name === hostname && row.detail !== 'no_material') }
}

export const layout = settings
export const head = (req: Request) => ({ title: `${target(req)} - Settings` })
