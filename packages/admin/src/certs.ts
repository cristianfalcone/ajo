// Parse per-name certificate renewal outcomes from the host projection.

import { dnsName } from './domains'
import { table, type Projection, type Table } from './projection'

/** One attempt: a name, whether its renewal path is healthy, and the word for why. */
export type CertRow = {
	name: string
	status: 'ok' | 'failed'
	/** Single-token detail the wrapper wrote: current, renewed, no_material,
	 * acme_status_<n>. Shown verbatim, never interpreted. */
	detail: string
}

/** The `ajo.certs.state/v1` projection, parsed whole. */
export type CertsState = Table<CertRow>
export type CertsRecord = Projection<CertsState>

export const CERTS_SCHEMA = 'ajo.certs.state/v1'

const STATUSES = ['ok', 'failed']
const DETAIL = /^[a-z0-9_]{1,64}$/

export const parseCertsState = (text: string): CertsRecord => {
	const seen = new Set<string>()
	return table(text, CERTS_SCHEMA, {
		results: ['ready', 'degraded'],
		fields: { cert: 4 },
		row: ([, name, status, detail]) => {
			// The name first boot validated and the vhosts carry; a dotless host name is valid here.
			// Two rows for one name is not a report, it is a contradiction.
			if (!dnsName(name) || !STATUSES.includes(status) || !DETAIL.test(detail) || seen.has(name)) return undefined
			seen.add(name)
			return { name, status: status as CertRow['status'], detail }
		},
	})
}
