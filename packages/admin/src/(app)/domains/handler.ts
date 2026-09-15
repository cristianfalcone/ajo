import { env, readText } from 'ajo-admin-host'
import { Failure } from 'ajo-kit'
import type { Request } from 'ajo-kit'
import * as auth from 'ajo-kit-auth'
import { parseAppsState } from '../../apps'
import { parseCertsState } from '../../certs'
import { domainApp, domainName, domainRequest } from '../../domains'
import type { DomainRequest, DomainsData } from '../../domains'
import { domainAvailable, domainReceipt, domains, requestDomain } from '../../domain-ops'
import { parseHostState, publicName } from '../../host'

/** Configuration requires a browser session even if a Bearer accompanies its cookie. */
export const browser = (req: Request) => {
	auth.authorize(req, 'config:manage')
	if (!req.session || req.token || /^\s*Bearer(?:\s|$)/i.test(req.headers.authorization ?? ''))
		throw new Failure(403, 'Use your browser session to manage domains')
}

const read = (path: string) => {
	try { return readText(path, { maxBytes: 16_384 }) } catch { return '' }
}
const site = () => {
	const host = parseHostState(read(env.get('AJO_STATE_FILE') ?? '/ajo/state/host.tsv'))
	return host.kind === 'ok' ? publicName(host.record.hostname) : undefined
}

export const page = async (req: Request): Promise<DomainsData> => {
	browser(req)
	req.track?.('host')
	const now = Math.floor(Date.now() / 1000)
	let request: DomainRequest | undefined
	if (req.query?.id !== undefined) {
		const value = { id: req.query.id, operation: req.query.operation, app: req.query.app, domain: req.query.domain }
		if (!domainRequest(value)) throw new Failure(400, 'Invalid domain receipt identity')
		request = value
	}
	const record = domains()
	const apps = parseAppsState(read(env.get('AJO_APPS_FILE') ?? '/ajo/state/apps/apps.tsv'))
	const certs = parseCertsState(read(env.get('AJO_CERTS_FILE') ?? '/ajo/state/certs/certs.tsv'))
	return {
		domains: record,
		apps: apps.kind === 'ok' ? apps.record.apps.map(row => row.name).filter(domainApp).sort() : [],
		certs: certs.kind === 'ok' && record.kind === 'ok'
			? certs.record.certs.filter(cert => record.record.domains.some(row => row.name === cert.name)) : [],
		operable: domainAvailable(), now,
		...(request && { request, receipt: domainReceipt(request, now) }),
	}
}

export const head = async (req: Request) => { browser(req); return { title: 'Domains' } }

export const actions = {
	request: async (req: Request) => {
		browser(req)
		const { operation, app, domain, confirm } = req.body ?? {}
		if (typeof operation !== 'string' || !['add', 'check', 'remove'].includes(operation) || !domainApp(app) || !domainName(domain))
			throw new Failure(400, 'Use a production App and a lowercase domain without a path or port')
		const host = site()
		if (!host) throw new Failure(503, 'The host name is not available')
		if (domain === host || domain.endsWith(`.${host}`)) throw new Failure(400, 'The host namespace is reserved')
		if (operation === 'remove' && confirm !== domain) throw new Failure(400, 'Type the exact domain to confirm removal')
		let request: DomainRequest
		try { request = requestDomain(operation as DomainRequest['operation'], app, domain) }
		catch { throw new Failure(503, 'Domain request was not confirmed sent. Check the host before retrying.') }
		return { redirect: `/domains?${new URLSearchParams(request)}` }
	},
}
