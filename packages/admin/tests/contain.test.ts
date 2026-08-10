// The containment projection parser: the sweep publishes every minute, and
// the one thing the parser must never do is turn a broken or foreign file
// into "contained" — an invalid record is a visible incident, never a pass.

import { describe, expect, test } from 'vitest'
import { parseContainState } from '../src/contain'

const record = (over: Partial<Record<string, string>> = {}) => [
	`schema\t${over.schema ?? 'ajo.contain.state/v1'}`,
	`generated\t${over.generated ?? '1786200000'}`,
	`result\t${over.result ?? 'ok'}`,
	`reason\t${over.reason ?? ''}`,
	`contained\t${over.contained ?? '3'}`,
	'',
].join('\n')

describe('the containment projection', () => {
	test('a clean sweep parses whole', () => {
		const parsed = parseContainState(record())
		expect(parsed).toEqual({
			kind: 'ok',
			record: { generated: 1786200000, result: 'ok', reason: '', contained: 3 },
		})
	})

	test('a failed sweep carries its reason and its partial count', () => {
		const parsed = parseContainState(record({ result: 'failed', reason: 'operator_listing_failed', contained: '0' }))
		expect(parsed).toEqual({
			kind: 'ok',
			record: { generated: 1786200000, result: 'failed', reason: 'operator_listing_failed', contained: 0 },
		})
	})

	test('zero contained on an empty host is legal', () => {
		const parsed = parseContainState(record({ contained: '0' }))
		expect(parsed.kind).toBe('ok')
	})

	test('a foreign schema is invalid, named', () => {
		expect(parseContainState(record({ schema: 'ajo.contain.state/v9' })))
			.toEqual({ kind: 'invalid', schema: 'ajo.contain.state/v9' })
	})

	test('ok with a reason is a contradiction, not a report', () => {
		expect(parseContainState(record({ reason: 'leftover' })).kind).toBe('invalid')
	})

	test('failed without a reason is refusal, not tolerance', () => {
		expect(parseContainState(record({ result: 'failed', reason: '' })).kind).toBe('invalid')
	})

	test('a non-numeric count never becomes a number', () => {
		expect(parseContainState(record({ contained: '-1' })).kind).toBe('invalid')
		expect(parseContainState(record({ contained: 'three' })).kind).toBe('invalid')
	})

	test('trailing garbage is invalid: the record has exactly five lines', () => {
		expect(parseContainState(record() + 'extra\trow\n').kind).toBe('invalid')
	})
})
