// Parse the periodic verification of launch-time resource containment.

import { table, type Projection } from './projection'

/** The `ajo.contain.state/v1` projection, parsed whole. */
export type ContainState = {
	generated: number
	result: string
	/** Single-token reason the sweep wrote on failure; empty when ok. */
	reason: string
	/** Containers whose ceiling landed this run. */
	contained: number
}

export type ContainRecord = Projection<ContainState>

export const CONTAIN_SCHEMA = 'ajo.contain.state/v1'

const count = /^(0|[1-9][0-9]*)$/

export const parseContainState = (text: string): ContainRecord => {
	const parsed = table(text, CONTAIN_SCHEMA, {
		results: ['ok', 'failed'],
		reason: /^[a-z0-9_]{1,64}$/,
		fields: { contained: 2 },
		row: ([, contained]) => count.test(contained) ? Number(contained) : undefined,
	})
	if (parsed.kind !== 'ok') return parsed
	const { rows: [contained, ...extra], ...header } = parsed.record
	return contained === undefined || extra.length ? { kind: 'invalid', schema: CONTAIN_SCHEMA } : { kind: 'ok', record: { ...header, contained } }
}
