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
		expect(parsed.record.rows).toEqual([])
	})

	test('a ready projection with app rows, fields verbatim', () => {
		const parsed = parseAppsState(golden([APP]))
		expect(parsed.kind).toBe('ok')
		if (parsed.kind !== 'ok') return
		expect(parsed.record.rows).toEqual([{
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
		expect(parsed.record.rows[0].rss).toBeUndefined()
		expect(parsed.record.rows[0].cpu).toBeUndefined()
		expect(parsed.record.rows[1].rss).toBe(0)
		expect(parsed.record.rows[1].cpu).toBe(0)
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
		expect(parsed.record.rows).toEqual([])
	})
})

describe('what the parser refuses', () => {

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

})
