// The previews projection parser fails closed like every projection parser.
// The rows are appointments: a name, its last deploy, its expiry — and a
// clock that runs backwards (expiry at or before the deploy) is a bug, not
// a row.

import { describe, expect, test } from 'vitest'
import { parsePreviewsState, PREVIEWS_SCHEMA } from '../src/previews'

const projection = (rows: string[], over: Partial<Record<'schema' | 'generated' | 'result' | 'reason', string>> = {}) => [
	`schema\t${over.schema ?? PREVIEWS_SCHEMA}`,
	`generated\t${over.generated ?? '1786300000'}`,
	`result\t${over.result ?? 'ready'}`,
	`reason\t${over.reason ?? ''}`,
	...rows,
	'',
].join('\n')

describe('the golden file', () => {
	test('a ready projection parses whole', () => {
		const parsed = parsePreviewsState(projection([
			'preview\tdf7c7a.blog\t1786200000\t1786804800',
		]))

		expect(parsed).toEqual({
			kind: 'ok',
			record: {
				generated: 1786300000,
				result: 'ready',
				reason: '',
				previews: [{ name: 'df7c7a.blog', deployed: 1786200000, expires: 1786804800 }],
			},
		})
	})

	test('no previews alive is a legal, quiet report', () => {
		expect(parsePreviewsState(projection([])).kind).toBe('ok')
	})
})

describe('what the parser refuses', () => {
	const invalid = (text: string) => {
		expect(parsePreviewsState(text).kind).toBe('invalid')
	}

	test('a different schema is a different contract', () => {
		invalid(projection([], { schema: 'ajo.previews.state/v2' }))
	})

	test('only dotted preview names belong here — never an App, never staging', () => {
		invalid(projection(['preview\tblog\t1786200000\t1786804800']))
		invalid(projection(['preview\tstaging.blog\t1786200000\t1786804800']))
		invalid(projection(['preview\ta.b.blog\t1786200000\t1786804800']))
	})

	test('a clock that runs backwards is a bug, not a row', () => {
		invalid(projection(['preview\tdf7c7a.blog\t1786804800\t1786200000']))
		invalid(projection(['preview\tdf7c7a.blog\t1786200000\t1786200000']))
	})

	test('rows are exactly four fields tagged preview, epochs positive', () => {
		invalid(projection(['preview\tdf7c7a.blog\t1786200000']))
		invalid(projection(['preview\tdf7c7a.blog\t0\t1786804800']))
		invalid(projection(['expiry\tdf7c7a.blog\t1786200000\t1786804800']))
	})

	test('two appointments for one name is a contradiction', () => {
		invalid(projection([
			'preview\tdf7c7a.blog\t1786200000\t1786804800',
			'preview\tdf7c7a.blog\t1786300000\t1786904800',
		]))
	})
})
