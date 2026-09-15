// Parse the host's security findings without performing package or network I/O.

import { projection } from './projection'

/** One known vulnerability with a fix the host does not have. */
export type Finding = {
	package: string
	installed: string
	fixed: string
	/** The advisory id verbatim: CVE-…, GHSA-…, XSA-… — never interpreted. */
	advisory: string
}

/** The `ajo.security.state/v1` projection, parsed whole. */
export type SecurityState = {
	generated: number
	result: string
	reason: string
	findings: Finding[]
}

export type SecurityRecord =
	| { kind: 'missing' }
	| { kind: 'invalid'; schema: string }
	| { kind: 'ok'; record: SecurityState }

export const SECURITY_SCHEMA = 'ajo.security.state/v1'

const RESULTS = ['ready', 'degraded']
// apk package names and versions; permissive on purpose inside a closed
// alphabet — apk owns these grammars, this only refuses garbage and tabs.
const PACKAGE = /^[a-z0-9][a-z0-9._+-]{0,127}$/
const VERSION = /^[A-Za-z0-9._+~-]{1,128}$/
const ADVISORY = /^[A-Za-z0-9:-]{2,64}$/
const REASON = /^[a-z_]{1,64}$/

export const parseSecurityState = (text: string): SecurityRecord => {
	const content = projection(text, SECURITY_SCHEMA)
	if (content.kind === 'invalid') return content
	const { header } = content
	const reject = (): SecurityRecord => ({ kind: 'invalid', schema: SECURITY_SCHEMA })

	if (!RESULTS.includes(header.result)) return reject()
	if (header.result === 'ready' && header.reason !== '') return reject()
	if (header.result === 'degraded' && !REASON.test(header.reason)) return reject()

	const seen = new Set<string>()
	const findings: Finding[] = []
	for (const line of content.rows) {
		const fields = line.split('\t')
		if (fields.length !== 5 || fields[0] !== 'finding') return reject()
		const [, name, installed, fixed, advisory] = fields
		if (!PACKAGE.test(name)) return reject()
		if (!VERSION.test(installed) || !VERSION.test(fixed)) return reject()
		if (!ADVISORY.test(advisory)) return reject()
		const key = `${name}\t${fixed}\t${advisory}`
		if (seen.has(key)) return reject()
		seen.add(key)
		findings.push({ package: name, installed, fixed, advisory })
	}
	if (header.result === 'degraded' && findings.length > 0) return reject()

	return {
		kind: 'ok',
		record: {
			generated: Number(header.generated),
			result: header.result,
			reason: header.reason,
			findings,
		},
	}
}
