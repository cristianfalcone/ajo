// The security projection parser fails closed like every projection parser.
// The rows are the daily secdb comparison's findings; the assertions guard
// the two lies the file could tell — a degraded run that still reports
// findings (claiming and failing at once), and garbage passing as advisory.

import { describe, expect, test } from 'vitest'
import { parseSecurityState, SECURITY_SCHEMA } from '../src/security'

const projection = (rows: string[], over: Partial<Record<'schema' | 'generated' | 'result' | 'reason', string>> = {}) => [
	`schema\t${over.schema ?? SECURITY_SCHEMA}`,
	`generated\t${over.generated ?? '1786500000'}`,
	`result\t${over.result ?? 'ready'}`,
	`reason\t${over.reason ?? ''}`,
	...rows,
	'',
].join('\n')

describe('the golden file', () => {
	test('a ready projection parses whole, advisories verbatim', () => {
		const parsed = parseSecurityState(projection([
			'finding\tnginx\t1.30.4-r0\t1.30.5-r0\tCVE-2026-1234',
			'finding\tbusybox\t1.37.0-r31\t1.37.0-r32\tGHSA-abcd-1234-efgh',
		]))

		expect(parsed).toEqual({
			kind: 'ok',
			record: {
				generated: 1786500000,
				result: 'ready',
				reason: '',
				findings: [
					{ package: 'nginx', installed: '1.30.4-r0', fixed: '1.30.5-r0', advisory: 'CVE-2026-1234' },
					{ package: 'busybox', installed: '1.37.0-r31', fixed: '1.37.0-r32', advisory: 'GHSA-abcd-1234-efgh' },
				],
			},
		})
	})

	test('zero findings is a legal, clean report', () => {
		expect(parseSecurityState(projection([])).kind).toBe('ok')
	})

	test('a degraded run carries its reason and no rows', () => {
		const parsed = parseSecurityState(projection([], { result: 'degraded', reason: 'source_unreachable' }))
		expect(parsed.kind).toBe('ok')
		expect(parsed.kind === 'ok' && parsed.record.reason).toBe('source_unreachable')
	})
})

describe('what the parser refuses', () => {
	const invalid = (text: string) => {
		expect(parseSecurityState(text).kind).toBe('invalid')
	}

	test('a different schema is a different contract', () => {
		invalid(projection([], { schema: 'ajo.security.state/v2' }))
	})

	test('header shapes are the contract', () => {
		invalid(projection([], { generated: '0' }))
		invalid(projection([], { result: 'fine' }))
		invalid(projection([], { result: 'ready', reason: 'but' }))
		invalid(projection([], { result: 'degraded', reason: 'It Broke Badly' }))
	})

	// A checker that failed AND reports findings is claiming and failing at
	// once: reject whole rather than trust either half.
	test('a degraded run with findings aboard rejects whole', () => {
		invalid(projection(['finding\tnginx\t1.30.4-r0\t1.30.5-r0\tCVE-2026-1234'],
			{ result: 'degraded', reason: 'source_unreachable' }))
	})

	test('rows are exactly five fields tagged finding', () => {
		invalid(projection(['finding\tnginx\t1.30.4-r0\t1.30.5-r0']))
		invalid(projection(['finding\tnginx\t1.30.4-r0\t1.30.5-r0\tCVE-1\textra']))
		invalid(projection(['cve\tnginx\t1.30.4-r0\t1.30.5-r0\tCVE-2026-1234']))
	})

	test('garbage never passes as a package, version or advisory', () => {
		invalid(projection(['finding\tNginx\t1.30.4-r0\t1.30.5-r0\tCVE-2026-1234']))
		invalid(projection(['finding\tnginx\t\t1.30.5-r0\tCVE-2026-1234']))
		invalid(projection(['finding\tnginx\t1.30.4-r0\t1.30.5-r0\tCVE 2026 1234']))
	})

	test('a duplicate finding is a contradiction, not emphasis', () => {
		invalid(projection([
			'finding\tnginx\t1.30.4-r0\t1.30.5-r0\tCVE-2026-1234',
			'finding\tnginx\t1.30.4-r0\t1.30.5-r0\tCVE-2026-1234',
		]))
	})
})
