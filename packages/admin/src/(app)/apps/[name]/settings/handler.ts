import type { Request } from 'ajo-kit'
import { parseCertsState } from '../../../../certs'
import { CERTS, HOST, load } from '../../../../files'
import { parseHostState, publicName } from '../../../../host'

export type SettingsData = { name: string; path: string; url?: string; serving?: boolean }

export const settings = (req: Request): SettingsData => {
	const name = req.params.name!
	req.track?.('host')
	const host = load(HOST, parseHostState)
	const site = host.kind === 'ok' ? publicName(host.record.hostname) : undefined
	const url = site ? `https://${name}.${site}` : undefined
	if (!url) return { name, path: req.path }
	const certs = load(CERTS, parseCertsState)
	const hostname = url.slice('https://'.length)
	return { name, path: req.path, url, serving: certs.kind === 'ok' && certs.record.rows.some(row => row.name === hostname && row.detail !== 'no_material') }
}

export const layout = settings
export const head = (req: Request) => ({ title: `${req.params.name} - Settings` })
