// The certs projection parser fails closed like every projection parser.
// What it carries is renewal outcomes, not expiry dates: the admin has no
// openssl and no business reading pem files — renewal FAILING is the
// earlier, actionable event, and these assertions keep the file honest.

import { describe, expect, test } from 'vitest'
import { parseCertsState, CERTS_SCHEMA } from '../src/certs'

const projection = (rows: string[], over: Partial<Record<'schema' | 'generated' | 'result' | 'reason', string>> = {}) => [
	`schema\t${over.schema ?? CERTS_SCHEMA}`,
	`generated\t${over.generated ?? '1786500000'}`,
	`result\t${over.result ?? 'ready'}`,
	`reason\t${over.reason ?? ''}`,
	...rows,
	'',
].join('\n')

describe('the golden file', () => {
	test('a ready projection parses whole', () => {
		const parsed = parseCertsState(projection([
			'cert\tcanary.ajo.dev\tok\tcurrent',
			'cert\tdemo.canary.ajo.dev\tfailed\tacme_status_1',
		]))

		expect(parsed).toEqual({
			kind: 'ok',
			record: {
				generated: 1786500000,
				result: 'ready',
				reason: '',
				certs: [
					{ name: 'canary.ajo.dev', status: 'ok', detail: 'current' },
					{ name: 'demo.canary.ajo.dev', status: 'failed', detail: 'acme_status_1' },
				],
			},
		})
	})

	test('a dotless host name renew-cert accepts still parses', () => {
		expect(parseCertsState(projection(['cert\tajo-server\tok\tcurrent'])).kind).toBe('ok')
	})

	test('a projection with no names yet is legal and empty', () => {
		const parsed = parseCertsState(projection([]))
		expect(parsed.kind).toBe('ok')
	})
})

describe('what the parser refuses', () => {
	const invalid = (text: string) => {
		const parsed = parseCertsState(text)
		expect(parsed.kind).toBe('invalid')
		return parsed
	}

	test('a different schema is a different contract', () => {
		const parsed = invalid(projection([], { schema: 'ajo.certs.state/v2' }))
		expect(parsed.kind === 'invalid' && parsed.schema).toBe('ajo.certs.state/v2')
	})

	test('header order and value shapes are the contract', () => {
		invalid(projection([], { generated: '0' }))
		invalid(projection([], { result: 'fine' }))
		invalid(projection([], { result: 'ready', reason: 'but' }))
		invalid(projection([], { result: 'degraded' }))
	})

	test('rows are exactly four fields tagged cert, statuses closed', () => {
		invalid(projection(['cert\tcanary.ajo.dev\tok']))
		invalid(projection(['cert\tcanary.ajo.dev\tok\tcurrent\textra']))
		invalid(projection(['pem\tcanary.ajo.dev\tok\tcurrent']))
		invalid(projection(['cert\tcanary.ajo.dev\trenewing\tcurrent']))
	})

	test('a name outside the public shape never parses', () => {
		invalid(projection(['cert\tCanary.Ajo.Dev\tok\tcurrent']))
		invalid(projection(['cert\t-canary.ajo.dev\tok\tcurrent']))
		invalid(projection(['cert\tcanary..ajo.dev\tok\tcurrent']))
		invalid(projection(['cert\tcanary-.ajo.dev\tok\tcurrent']))
		invalid(projection([`cert\t${'a'.repeat(64)}.ajo.dev\tok\tcurrent`]))
	})

	test('a detail with spaces or provider prose never parses', () => {
		invalid(projection(['cert\tcanary.ajo.dev\tfailed\tsomething went wrong']))
	})

	test('two rows for one name is a contradiction, not a report', () => {
		invalid(projection([
			'cert\tcanary.ajo.dev\tok\tcurrent',
			'cert\tcanary.ajo.dev\tfailed\tacme_status_1',
		]))
	})
})
