// Pure parser for the security projection (`ajo.security.state/v1`): the
// daily comparison of everything installed against the Alpine Security
// Database, reduced to one row per (origin, fixed version, advisory) whose
// fix the host does not carry yet. Fail-closed like every projection
// parser; a degraded file carries its reason and no rows — a checker that
// failed AND reported findings would be claiming and failing at once.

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

const HEADER = ['schema', 'generated', 'result', 'reason']
const RESULTS = ['ready', 'degraded']
const positive = /^[1-9][0-9]*$/
// apk package names and versions; permissive on purpose inside a closed
// alphabet — apk owns these grammars, this only refuses garbage and tabs.
const PACKAGE = /^[a-z0-9][a-z0-9._+-]{0,127}$/
const VERSION = /^[A-Za-z0-9._+~-]{1,128}$/
const ADVISORY = /^[A-Za-z0-9:-]{2,64}$/
const REASON = /^[a-z_]{1,64}$/

const split = (line: string): [string, string] | undefined => {
	const at = line.indexOf('\t')
	return at === -1 ? undefined : [line.slice(0, at), line.slice(at + 1)]
}

export const parseSecurityState = (text: string): SecurityRecord => {
	const lines = text.split('\n')
	if (lines[lines.length - 1] === '') lines.pop()

	const first = lines[0] === undefined ? undefined : split(lines[0])
	const schema = first && first[0] === 'schema' ? first[1] : (lines[0] ?? '')
	const reject = (): SecurityRecord => ({ kind: 'invalid', schema })

	if (!first || first[0] !== 'schema' || first[1] !== SECURITY_SCHEMA) return reject()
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
	if (header.result === 'degraded' && !REASON.test(header.reason)) return reject()

	const seen = new Set<string>()
	const findings: Finding[] = []
	for (let index = HEADER.length; index < lines.length; index++) {
		const fields = lines[index].split('\t')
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
