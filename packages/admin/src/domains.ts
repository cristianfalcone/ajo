// Client-safe domain contracts. Filesystem access belongs to domain-ops.ts.
import type { CertRow } from './certs'
import { APP, reserved } from './group'
import { projection } from './projection'

/** One production App's exact host-owned domain registration. */
export type Domain = { app: string; name: string; active: boolean; detail: string }
export type DomainsRecord =
	| { kind: 'missing' }
	| { kind: 'invalid'; schema: string }
	| { kind: 'ok'; record: { generated: number; domains: Domain[] } }
export type DomainOperation = 'add' | 'check' | 'remove'
/** Immutable identity of a submitted host operation. */
export type DomainRequest = { id: string; operation: DomainOperation; app: string; domain: string }
export type DomainReceipt = DomainRequest & {
	schema: 'ajo.domain.result/v1'
	state: 'pending' | 'succeeded' | 'failed' | 'refused' | 'interrupted'
	detail: string
	challenge: string
	expires: number
	generated: number
}
export type ReceiptRecord = { kind: 'missing' | 'invalid' } | { kind: 'ok'; record: DomainReceipt }
/** Owner-only route data; no environment values are projected. */
export type DomainsData = {
	target: string
	defaultUrl?: string
	defaultServing: boolean
	domains: DomainsRecord
	certs: CertRow[]
	operable: boolean
	now: number
	request?: DomainRequest
	receipt?: ReceiptRecord
}

export const DOMAINS_SCHEMA = 'ajo.domains.state/v1'
const DETAIL = /^[a-z0-9_]{1,64}$/
const KEYS = ['app', 'challenge', 'detail', 'domain', 'expires', 'generated', 'id', 'operation', 'schema', 'state']

/** Only a production base name can own a domain. */
export const domainApp = (value: unknown): value is string => typeof value === 'string' &&
	APP.test(value) && !reserved.includes(value)
/** Lowercase DNS name: labels of at most 63 characters, 253 in total; no wildcard, port, path or normalization. */
export const dnsName = (value: unknown): value is string => typeof value === 'string' && value.length <= 253 &&
	value.split('.').every(label => /^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/.test(label))
/** Canonical public DNS name: a DNS name with at least one dot. */
export const domainName = (value: unknown): value is string => dnsName(value) && value.includes('.')
/** Validate the exact tuple before it can enter a path or FIFO record. */
export const domainRequest = (value: unknown): value is DomainRequest => {
	if (!value || typeof value !== 'object') return false
	const row = value as Record<string, unknown>
	return typeof row.id === 'string' && /^[A-Za-z0-9-]{1,64}$/.test(row.id) &&
		typeof row.operation === 'string' && ['add', 'check', 'remove'].includes(row.operation) && domainApp(row.app) && domainName(row.domain)
}

/** Reject malformed, duplicate or partial domain projections as a whole. */
export const parseDomainsState = (text: string): DomainsRecord => {
	const content = projection(text, DOMAINS_SCHEMA)
	if (content.kind === 'invalid') return content
	const reject = (): DomainsRecord => ({ kind: 'invalid', schema: DOMAINS_SCHEMA })
	if (text.length > 65_536 || !Number.isSafeInteger(Number(content.header.generated)) ||
		content.header.result !== 'ready' || content.header.reason !== '' || content.rows.length > 152) return reject()
	const domains: Domain[] = []
	for (const line of content.rows) {
		const [kind, app, name, active, detail, extra] = line.split('\t')
		if (kind !== 'domain' || extra !== undefined || !domainApp(app) || !domainName(name) ||
			!['true', 'false'].includes(active) || !DETAIL.test(detail ?? '') ||
			domains.some(row => row.name === name)) return reject()
		domains.push({ app, name, active: active === 'true', detail })
	}
	return { kind: 'ok', record: { generated: Number(content.header.generated), domains } }
}

/** Read one recent, complete private result bound to its requested identity. */
export const parseDomainReceipt = (text: string, request: DomainRequest, now: number): ReceiptRecord => {
	const invalid: ReceiptRecord = { kind: 'invalid' }
	if (text.length > 2048 || !domainRequest(request) || !Number.isSafeInteger(now) || now <= 0) return invalid
	let value: unknown
	try { value = JSON.parse(text) } catch { return invalid }
	if (!value || typeof value !== 'object' || Array.isArray(value) || !domainRequest(value)) return invalid
	const row = value as Record<string, unknown>
	if (Object.keys(row).sort().join(',') !== KEYS.join(',') ||
		// Values have closed alphabets below, so additional JSON property tokens
		// can only be duplicate keys, including escaped spellings of a key.
		(text.match(/"(?:[^"\\]|\\.)*"\s*:/g)?.length ?? 0) !== KEYS.length ||
		row.schema !== 'ajo.domain.result/v1' ||
		['id', 'operation', 'app', 'domain'].some(key => row[key] !== request[key as keyof DomainRequest]) ||
		typeof row.state !== 'string' || !['pending', 'succeeded', 'failed', 'refused', 'interrupted'].includes(row.state) ||
		typeof row.detail !== 'string' || !DETAIL.test(row.detail) ||
		typeof row.generated !== 'number' || !Number.isSafeInteger(row.generated) || row.generated <= 0 ||
		row.generated > now + 5 || row.generated < now - 86400 ||
		typeof row.expires !== 'number' || !Number.isSafeInteger(row.expires)) return invalid
	if (row.state === 'pending') {
		if (row.operation !== 'add' || typeof row.challenge !== 'string' || !/^[a-f0-9]{64}$/.test(row.challenge) ||
			row.expires <= 0 || row.expires > row.generated + 3600) return invalid
	} else if (row.challenge !== '' || row.expires !== 0) return invalid
	return { kind: 'ok', record: row as DomainReceipt }
}
