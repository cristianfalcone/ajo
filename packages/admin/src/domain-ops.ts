// Server-only host adapter. The registry and receipts remain host-owned.
import { readText, stat, writePipe } from 'ajo-admin-host'
import { randomBase64Url, sha256Hex } from 'ajo-kit/platform'
import { join } from './path'
import { domainRequest, parseDomainReceipt, parseDomainsState } from './domains'
import type { DomainOperation, DomainRequest, DomainsRecord, ReceiptRecord } from './domains'
import { DOMAIN_RESULTS, DOMAINS, FIFO, load } from './files'

/** Read the public projection with its protocol size bound. */
export const domains = (): DomainsRecord => load(DOMAINS, parseDomainsState, 65_536)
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
