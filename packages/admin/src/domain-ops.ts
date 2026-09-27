// Server-only host adapter. The registry and receipts remain host-owned.
import { domainRequest, parseDomainsState } from './domains'
import type { DomainOperation, DomainReceipt, DomainRequest, DomainsRecord } from './domains'
import { DOMAINS, load } from './files'
import * as hostops from './hostops'

/** Read the public projection with its protocol size bound. */
export const domains = (): DomainsRecord => load(DOMAINS, parseDomainsState, 65_536)
/** Submit one exact request. Host publication, not this write, confirms completion. */
export const requestDomain = (operation: DomainOperation, app: string, domain: string): DomainRequest => {
	const request = { id: hostops.id(), operation, app, domain }
	if (!domainRequest(request)) throw new Error('Invalid domain request')
	hostops.send(`ajo.domain.request/v1\t${request.id}\t${operation}\t${app}\t${domain}\n`)
	return request
}
/** Read only the caller-selected receipt, bound to the whole request; a pending one carries its challenge. */
export const domainReceipt = (request: DomainRequest): hostops.Read<DomainReceipt> => {
	const read = hostops.receipt('domain', request.id, request.app)
	if (read.kind !== 'ok') return read
	const { operation, domain, state, challenge, expires } = read.record
	if (operation !== request.operation || domain !== request.domain) return { kind: 'invalid' }
	if (state === 'pending' && (typeof challenge !== 'string' || !Number.isSafeInteger(expires))) return { kind: 'invalid' }
	return read as hostops.Read<DomainReceipt>
}
