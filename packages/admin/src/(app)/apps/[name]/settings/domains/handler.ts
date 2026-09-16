import { env, readText } from 'ajo-admin-host'
import { Failure, type Request } from 'ajo-kit'
import { parseCertsState } from '../../../../../certs'
import { domainName, domainRequest } from '../../../../../domains'
import type { DomainRequest, DomainsData, DomainsRecord } from '../../../../../domains'
import { domainAvailable, domainReceipt, domains, requestDomain } from '../../../../../domain-ops'
import { settings, target } from '../handler'

const read = (path: string) => {
	try { return readText(path, { maxBytes: 16_384 }) } catch { return '' }
}

export const page = async (req: Request): Promise<DomainsData> => {
	const app = target(req)
	req.track?.('host')
	const now = Math.floor(Date.now() / 1000)
	let request: DomainRequest | undefined
	if (req.query?.id !== undefined) {
		if (req.query.app !== undefined && req.query.app !== app) throw new Failure(400, 'Domain receipt belongs to another App')
		const value = { id: req.query.id, operation: req.query.operation, app, domain: req.query.domain }
		if (!domainRequest(value)) throw new Failure(400, 'Invalid domain receipt identity')
		request = value
	}
	const all = domains()
	const record: DomainsRecord = all.kind === 'ok'
		? { kind: 'ok', record: { ...all.record, domains: all.record.domains.filter(row => row.app === app) } }
		: all
	const certs = parseCertsState(read(env.get('AJO_CERTS_FILE') ?? '/ajo/state/certs/certs.tsv'))
	const names = record.kind === 'ok' ? new Set(record.record.domains.map(row => row.name)) : new Set<string>()
	const defaults = settings(req)
	return {
		target: app,
		defaultUrl: defaults.url,
		defaultServing: defaults.serving ?? false,
		domains: record,
		certs: certs.kind === 'ok' ? certs.record.certs.filter(cert => names.has(cert.name)) : [],
		operable: domainAvailable(),
		now,
		...(request && { request, receipt: domainReceipt(request, now) }),
	}
}

export const head = async (req: Request) => ({ title: `${target(req)} - Domains` })

export const actions = {
	request: async (req: Request) => {
		const app = target(req)
		const { operation, domain, confirm } = req.body ?? {}
		if (req.body?.app !== undefined && req.body.app !== app) throw new Failure(400, 'Domain request belongs to another App')
		if (typeof operation !== 'string' || !['add', 'check', 'remove'].includes(operation) || !domainName(domain))
			throw new Failure(400, 'Use a production App and a lowercase domain without a path or port')
		const generated = settings(req).url
		const host = generated && new URL(generated).hostname.split('.').slice(1).join('.')
		if (!host) throw new Failure(503, 'The host name is not available')
		if (domain === host || domain.endsWith(`.${host}`)) throw new Failure(400, 'The host namespace is reserved')
		if (operation === 'remove' && confirm !== domain) throw new Failure(400, 'Type the exact domain to confirm removal')
		let request: DomainRequest
		try { request = requestDomain(operation as DomainRequest['operation'], app, domain) }
		catch { throw new Failure(503, 'Domain request was not confirmed sent. Check the host before retrying.') }
		return { redirect: `/apps/${app}/settings/domains?${new URLSearchParams(request)}` }
	},
}
