// Pure parser for the certs projection (`ajo.certs.state/v1`): renew-cert's
// per-name outcomes, republished after every run. The admin has no openssl
// and no business reading pem files — what it watches is renewal FAILING,
// which precedes any expiry by the whole renewal window. Same rule as every
// projection parser: no `node:` import; the read lives in handler.ts.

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

const HEADER = ['schema', 'generated', 'result', 'reason']
const RESULTS = ['ready', 'degraded']
const STATUSES = ['ok', 'failed']
const positive = /^[1-9][0-9]*$/
// The same public-name shape first boot renders and the vhosts carry:
// dotted lowercase labels, no edge dashes or dots.
const NAME = /^[a-z0-9](?:[a-z0-9.-]*[a-z0-9])?$/
const DETAIL = /^[a-z0-9_]{1,64}$/

const split = (line: string): [string, string] | undefined => {
	const at = line.indexOf('\t')
	return at === -1 ? undefined : [line.slice(0, at), line.slice(at + 1)]
}

export const parseCertsState = (text: string): CertsRecord => {
	const lines = text.split('\n')
	if (lines[lines.length - 1] === '') lines.pop()

	const first = lines[0] === undefined ? undefined : split(lines[0])
	const schema = first && first[0] === 'schema' ? first[1] : (lines[0] ?? '')
	const reject = (): CertsRecord => ({ kind: 'invalid', schema })

	if (!first || first[0] !== 'schema' || first[1] !== CERTS_SCHEMA) return reject()
	if (lines.length < HEADER.length) return reject()

	const header: Record<string, string> = {}
	for (let index = 1; index < HEADER.length; index++) {
		const pair = split(lines[index])
		if (!pair || pair[0] !== HEADER[index]) return reject()
		header[pair[0]] = pair[1]
	}

	if (!positive.test(header.generated)) return reject()
	if (!RESULTS.includes(header.result)) return reject()
	if (header.result === 'ready' && header.reason !== '') return reject()
	if (header.result === 'degraded' && header.reason === '') return reject()

	const seen = new Set<string>()
	const certs: CertRow[] = []
	for (let index = HEADER.length; index < lines.length; index++) {
		const fields = lines[index].split('\t')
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
