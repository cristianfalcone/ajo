// Parse per-name certificate renewal outcomes from the host projection.

import { projection } from './projection'

/** One attempt: a name, whether its renewal path is healthy, and the word for why. */
export type CertRow = {
	name: string
	status: 'ok' | 'failed'
	/** Single-token detail the wrapper wrote: current, renewed, no_material,
	 * acme_status_<n>. Shown verbatim, never interpreted. */
	detail: string
}

/** The `ajo.certs.state/v1` projection, parsed whole. */
export type CertsState = {
	generated: number
	result: string
	reason: string
	certs: CertRow[]
}

export type CertsRecord =
	| { kind: 'missing' }
	| { kind: 'invalid'; schema: string }
	| { kind: 'ok'; record: CertsState }

export const CERTS_SCHEMA = 'ajo.certs.state/v1'

const RESULTS = ['ready', 'degraded']
const STATUSES = ['ok', 'failed']
// The same public-name shape first boot renders and the vhosts carry:
// dotted lowercase labels, no edge dashes or dots.
const NAME = /^[a-z0-9](?:[a-z0-9.-]*[a-z0-9])?$/
const DETAIL = /^[a-z0-9_]{1,64}$/

export const parseCertsState = (text: string): CertsRecord => {
	const content = projection(text, CERTS_SCHEMA)
	if (content.kind === 'invalid') return content
	const { header } = content
	const reject = (): CertsRecord => ({ kind: 'invalid', schema: CERTS_SCHEMA })

	if (!RESULTS.includes(header.result)) return reject()
	if (header.result === 'ready' && header.reason !== '') return reject()
	if (header.result === 'degraded' && header.reason === '') return reject()

	const seen = new Set<string>()
	const certs: CertRow[] = []
	for (const line of content.rows) {
		const fields = line.split('\t')
		if (fields.length !== 4 || fields[0] !== 'cert') return reject()
		const [, name, status, detail] = fields
		if (!NAME.test(name) || name.includes('..')) return reject()
		if (!STATUSES.includes(status)) return reject()
		if (!DETAIL.test(detail)) return reject()
		// Two rows for one name is not a report, it is a contradiction.
		if (seen.has(name)) return reject()
		seen.add(name)
		certs.push({ name, status: status as CertRow['status'], detail })
	}

	return {
		kind: 'ok',
		record: {
			generated: Number(header.generated),
			result: header.result,
			reason: header.reason,
			certs,
		},
	}
}
