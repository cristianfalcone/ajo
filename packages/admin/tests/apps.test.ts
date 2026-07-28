// The parser is the contract between this App and the apps projection written
// by providers/digitalocean.sh at the workspace root. Same discipline as
// host.test.ts: every assertion names the drift it exists to catch, because a
// projection that changes shape silently is exactly how this screen would
// start printing confident wrong inventory.

import { describe, expect, test } from 'vitest'
import { parseAppsState } from '../src/apps'

const golden = (rows: string[] = []) => [
	'schema\tajo.apps.state/v1',
	'generated\t1753747200',
	'result\tready',
	'reason\t',
	...rows,
	'',
].join('\n')

const APP = 'app\tadmin\tlocalhost/admin:deploy\trunning\t2026-07-28 12:00:00 +0000 UTC\tUp 2 hours'

describe('the golden projections parse whole', () => {
	test('a ready projection with no apps', () => {
		const parsed = parseAppsState(golden())
		expect(parsed.kind).toBe('ok')
		if (parsed.kind !== 'ok') return
		expect(parsed.record.generated).toBe(1753747200)
		expect(parsed.record.result).toBe('ready')
		expect(parsed.record.apps).toEqual([])
	})

	test('a ready projection with app rows, fields verbatim', () => {
		const parsed = parseAppsState(golden([APP]))
		expect(parsed.kind).toBe('ok')
		if (parsed.kind !== 'ok') return
		expect(parsed.record.apps).toEqual([{
			name: 'admin',
			image: 'localhost/admin:deploy',
			state: 'running',
			created: '2026-07-28 12:00:00 +0000 UTC',
			status: 'Up 2 hours',
		}])
	})

	test('a degraded projection carries its reason and no apps', () => {
		const parsed = parseAppsState([
			'schema\tajo.apps.state/v1',
			'generated\t1753747200',
			'result\tdegraded',
			'reason\tpodman_unavailable',
			'',
		].join('\n'))
		expect(parsed.kind).toBe('ok')
		if (parsed.kind !== 'ok') return
		expect(parsed.record.reason).toBe('podman_unavailable')
		expect(parsed.record.apps).toEqual([])
	})
})

describe('what the parser refuses', () => {
	// Turns red when the schema gate is loosened: a different schema is a
	// different writer, and this reader has not been reviewed against it.
	test('a foreign schema is invalid and reported', () => {
		const parsed = parseAppsState(golden().replace('ajo.apps.state/v1', 'ajo.apps.state/v2'))
		expect(parsed).toEqual({ kind: 'invalid', schema: 'ajo.apps.state/v2' })
	})

	test('reordered header fields are drift, not tolerance', () => {
		const parsed = parseAppsState([
			'schema\tajo.apps.state/v1',
			'result\tready',
			'generated\t1753747200',
			'reason\t',
			'',
		].join('\n'))
		expect(parsed.kind).toBe('invalid')
	})

	// Number('') is 0 and Number('012') is 12: neither may become a timestamp.
	test('a generated value that is not a positive integer is invalid', () => {
		for (const generated of ['', '0', '012', 'now', '-5']) {
			expect(parseAppsState(golden().replace('1753747200', generated)).kind, generated).toBe('invalid')
		}
	})

	test('the result and reason cross-invariant holds in both directions', () => {
		expect(parseAppsState(golden().replace('reason\t', 'reason\tleftover')).kind).toBe('invalid')
		expect(parseAppsState(golden().replace('result\tready', 'result\tdegraded')).kind).toBe('invalid')
	})

	test('a degraded projection that still lists apps is invalid', () => {
		const parsed = parseAppsState([
			'schema\tajo.apps.state/v1',
			'generated\t1753747200',
			'result\tdegraded',
			'reason\tpodman_unavailable',
			APP,
			'',
		].join('\n'))
		expect(parsed.kind).toBe('invalid')
	})

	test('an app row with the wrong shape invalidates the whole file', () => {
		for (const row of [
			'app\tadmin\tlocalhost/admin:deploy\trunning\t2026-07-28',
			'app\t../etc\timg\trunning\tcreated\tUp',
			'app\tadmin\t\trunning\tcreated\tUp',
			'container\tadmin\timg\trunning\tcreated\tUp',
		]) {
			expect(parseAppsState(golden([row])).kind, row).toBe('invalid')
		}
	})

	test('an unrecognized first line reports itself as the schema', () => {
		expect(parseAppsState('what even is this\n')).toEqual({
			kind: 'invalid',
			schema: 'what even is this',
		})
	})

	test('an empty file is invalid, never an empty inventory', () => {
		expect(parseAppsState('').kind).toBe('invalid')
	})
})
