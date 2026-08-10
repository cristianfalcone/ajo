// Pure parser for the containment projection (`ajo.contain.state/v1`): the
// root sweep's outcome, republished every minute. The ceiling itself is the
// kernel's business; what the admin watches is the sweep RUNNING and
// SUCCEEDING — a guardian that stopped or failed must never read as
// contained tenants. Same rule as every projection parser: no `node:`
// import; the read lives in handler.ts.

/** The `ajo.contain.state/v1` projection, parsed whole. */
export type ContainState = {
	generated: number
	result: 'ok' | 'failed'
	/** Single-token reason the sweep wrote on failure; empty when ok. */
	reason: string
	/** Containers whose ceiling landed this run. */
	contained: number
}

export type ContainRecord =
	| { kind: 'missing' }
	| { kind: 'invalid'; schema: string }
	| { kind: 'ok'; record: ContainState }

export const CONTAIN_SCHEMA = 'ajo.contain.state/v1'

const HEADER = ['schema', 'generated', 'result', 'reason', 'contained']
const RESULTS = ['ok', 'failed']
const positive = /^[1-9][0-9]*$/
const count = /^(0|[1-9][0-9]*)$/
const REASON = /^[a-z0-9_]{1,64}$/

const split = (line: string): [string, string] | undefined => {
	const at = line.indexOf('\t')
	return at === -1 ? undefined : [line.slice(0, at), line.slice(at + 1)]
}

export const parseContainState = (text: string): ContainRecord => {
	const lines = text.split('\n')
	if (lines[lines.length - 1] === '') lines.pop()

	const first = lines[0] === undefined ? undefined : split(lines[0])
	const schema = first && first[0] === 'schema' ? first[1] : (lines[0] ?? '')
	const reject = (): ContainRecord => ({ kind: 'invalid', schema })

	if (!first || first[0] !== 'schema' || first[1] !== CONTAIN_SCHEMA) return reject()
	if (lines.length !== HEADER.length) return reject()

	const header: Record<string, string> = {}
	for (let index = 1; index < HEADER.length; index++) {
		const pair = split(lines[index])
		if (!pair || pair[0] !== HEADER[index]) return reject()
		header[pair[0]] = pair[1]
	}

	if (!positive.test(header.generated)) return reject()
	if (!RESULTS.includes(header.result)) return reject()
	if (header.result === 'ok' && header.reason !== '') return reject()
	if (header.result === 'failed' && !REASON.test(header.reason)) return reject()
	if (!count.test(header.contained)) return reject()

	return {
		kind: 'ok',
		record: {
			generated: Number(header.generated),
			result: header.result as ContainState['result'],
			reason: header.reason,
			contained: Number(header.contained),
		},
	}
}
