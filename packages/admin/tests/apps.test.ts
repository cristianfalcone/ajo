// The parser is the contract between this App and the apps projection written
// by src/providers/digitalocean.sh at the workspace root. Same discipline as
// host.test.ts: every assertion names the drift it exists to catch, because a
// projection that changes shape silently is exactly how this screen would
// start printing confident wrong inventory.

import { describe, expect, test } from 'vitest'
import { parseAppsState } from '../src/apps'

const golden = (rows: string[] = []) => [
	'schema\tajo.apps.state/v2',
	'generated\t1753747200',
	'result\tready',
	'reason\t',
	...rows,
	'',
].join('\n')

const APP = 'app\tadmin\tlocalhost/admin:deploy\trunning\t2026-07-28 12:00:00 +0000 UTC\tUp 2 hours\t60484\t12345'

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
			rss: 60484,
			cpu: 12345,
		}])
	})

	// The v2 measurement columns: `-` is the host saying it could not
	// measure -- a stopped container -- and parses to undefined, never zero.
	test('unmeasured metrics parse to absence, and zero stays a real zero', () => {
		const stopped = 'app\tdemo\tlocalhost/demo:deploy\texited\t2026-07-28 10:00:00 +0000 UTC\tExited (0)\t-\t-'
		const idle = 'app\tidle\tlocalhost/idle:deploy\trunning\t2026-07-28 10:00:00 +0000 UTC\tUp 1 minute\t0\t0'
		const parsed = parseAppsState(golden([stopped, idle]))
		expect(parsed.kind).toBe('ok')
		if (parsed.kind !== 'ok') return
		expect(parsed.record.apps[0].rss).toBeUndefined()
		expect(parsed.record.apps[0].cpu).toBeUndefined()
		expect(parsed.record.apps[1].rss).toBe(0)
		expect(parsed.record.apps[1].cpu).toBe(0)
	})

	test('a degraded projection carries its reason and no apps', () => {
		const parsed = parseAppsState([
			'schema\tajo.apps.state/v2',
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
	// different writer, and this reader has not been reviewed against it --
	// v1, the schema this parser grew up on, is now the foreign one.
	test('a foreign schema is invalid and reported', () => {
		const parsed = parseAppsState(golden().replace('ajo.apps.state/v2', 'ajo.apps.state/v1'))
		expect(parsed).toEqual({ kind: 'invalid', schema: 'ajo.apps.state/v1' })
	})

	test('reordered header fields are drift, not tolerance', () => {
		const parsed = parseAppsState([
			'schema\tajo.apps.state/v2',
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
			'schema\tajo.apps.state/v2',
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
			'app\tadmin\tlocalhost/admin:deploy\trunning\t2026-07-28 12:00:00 +0000 UTC\tUp 2 hours',
			'app\t../etc\timg\trunning\tcreated\tUp\t-\t-',
			'app\tadmin\t\trunning\tcreated\tUp\t-\t-',
			'container\tadmin\timg\trunning\tcreated\tUp\t-\t-',
			'app\tadmin\timg\trunning\tcreated\tUp\tNaN\t-',
			'app\tadmin\timg\trunning\tcreated\tUp\t-\t007',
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
