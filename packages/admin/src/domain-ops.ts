// Server-only host adapter. The registry and receipts remain host-owned.
import { env, readText, stat, writePipe } from 'ajo-admin-host'
import { randomBase64Url, sha256Hex } from 'ajo-kit/platform'
import { dirname, join } from './path'
import { domainRequest, parseDomainReceipt, parseDomainsState } from './domains'
import type { DomainOperation, DomainRequest, DomainsRecord, ReceiptRecord } from './domains'

export const DOMAINS = env.get('AJO_DOMAINS_FILE') ?? '/ajo/state/domains/domains.tsv'
const FIFO = env.get('AJO_OPS_FIFO') ?? '/ajo/ops/requests'
export const DOMAIN_RESULTS = join(dirname(FIFO), 'domains')

/** Read the public projection with its protocol size bound. */
export const domains = (): DomainsRecord => {
	try { return parseDomainsState(readText(DOMAINS, { maxBytes: 65_536 })) }
	catch { return { kind: 'missing' } }
}
/** The domain control capability needs both the FIFO and private result mount. */
export const domainAvailable = () => {
	try { return stat(FIFO).type === 'fifo' && stat(DOMAIN_RESULTS).type === 'directory' }
	catch { return false }
}
/** Submit one exact request. Host publication, not this write, confirms completion. */
export const requestDomain = (operation: DomainOperation, app: string, domain: string): DomainRequest => {
	const request = { id: sha256Hex(randomBase64Url(32)).slice(0, 32), operation, app, domain }
	if (!domainRequest(request)) throw new Error('Invalid domain request')
	if (!domainAvailable()) throw new Error('Domain operations are not mounted')
	writePipe(FIFO, `ajo.domain.request/v1\t${request.id}\t${operation}\t${app}\t${domain}\n`)
	return request
}
/** Read only the caller-selected receipt; never enumerate the private directory. */
export const domainReceipt = (request: DomainRequest, now: number): ReceiptRecord => {
	if (!domainRequest(request)) return { kind: 'invalid' }
	try {
		const path = join(DOMAIN_RESULTS, `${request.id}.json`)
		const info = stat(path)
		if (info.type !== 'file' || info.size > 2048) return { kind: 'invalid' }
		return parseDomainReceipt(readText(path, { maxBytes: 2048 }), request, now)
	} catch (error) {
		const failure = error as { code?: string; name?: string; message?: string }
		const missing = failure.code === 'ENOENT' || (failure.name === 'InternalError' && failure.message?.endsWith(': No such file or directory'))
		return { kind: missing ? 'missing' : 'invalid' }
	}
}
