// Parse the periodic verification of launch-time resource containment.

import { projection } from './projection'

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

const RESULTS = ['ok', 'failed']
const count = /^(0|[1-9][0-9]*)$/
const REASON = /^[a-z0-9_]{1,64}$/

export const parseContainState = (text: string): ContainRecord => {
	const content = projection(text, CONTAIN_SCHEMA)
	if (content.kind === 'invalid') return content
	const { header } = content
	const reject = (): ContainRecord => ({ kind: 'invalid', schema: CONTAIN_SCHEMA })

	if (!RESULTS.includes(header.result)) return reject()
	if (header.result === 'ok' && header.reason !== '') return reject()
	if (header.result === 'failed' && !REASON.test(header.reason)) return reject()
	if (content.rows.length !== 1 || !content.rows[0].startsWith('contained\t')) return reject()
	const contained = content.rows[0].slice(10)
	if (!count.test(contained)) return reject()

	return {
		kind: 'ok',
		record: {
			generated: Number(header.generated),
			result: header.result as ContainState['result'],
			reason: header.reason,
			contained: Number(contained),
		},
	}
}
