// Client-safe domain contracts. Filesystem access belongs to domain-ops.ts.
import type { CertRow } from './certs'
import { APP, reserved } from './group'
import type { Read, Receipt } from './hostops'
import { table, type Projection, type Table } from './projection'

/** One production App's exact host-owned domain registration. */
export type Domain = { app: string; name: string; active: boolean; detail: string }
export type DomainsRecord = Projection<Table<Domain>>
export type DomainOperation = 'add' | 'check' | 'remove'
/** Immutable identity of a submitted host operation. */
export type DomainRequest = { id: string; operation: DomainOperation; app: string; domain: string }
/** The host's receipt for one domain request; a pending add carries its TXT challenge. */
export type DomainReceipt = Receipt & { operation: DomainOperation; domain: string }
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
	receipt?: Read<DomainReceipt>
}

export const DOMAINS_SCHEMA = 'ajo.domains.state/v1'
const DETAIL = /^[a-z0-9_]{1,64}$/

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
	const names = new Set<string>()
	const parsed = table(text, DOMAINS_SCHEMA, {
		results: ['ready'],
		fields: { domain: 5 },
		row: ([, app, name, active, detail]) => {
			if (!domainApp(app) || !domainName(name) || !['true', 'false'].includes(active) || !DETAIL.test(detail) || names.has(name)) return undefined
			names.add(name)
			return { app, name, active: active === 'true', detail }
		},
	})
	return parsed.kind === 'ok' && (text.length > 65_536 || !Number.isSafeInteger(parsed.record.generated) || parsed.record.rows.length > 152)
		? { kind: 'invalid', schema: DOMAINS_SCHEMA }
		: parsed
}
