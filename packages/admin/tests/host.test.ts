// The parser is the contract between this App and `write_state_content` in
// src/providers/digitalocean.sh at the workspace root. Every assertion here names the drift it
// exists to catch, because a projection that changes shape silently is exactly
// how this screen would start printing confident wrong numbers.

import { describe, expect, test } from 'vitest'
import {
	duration,
	mib,
	bytesApprox,
	parseCpuCount,
	parseHostState,
	parseLoadavg,
	parseMeminfo,
	parseUptime,
} from '../src/host'

const GOLDEN = [
	'schema\tajo.hostimage.state/v1',
	'result\tready',
	'host_key_type\tssh-ed25519',
	'host_key_fingerprint\tSHA256:0Q6bTLrCkKPGVJDLj4C1MoWMSC0kLmqYX1Amof2fdKs',
	'dmi_vendor\tDigitalOcean',
	'hostname\tajo-server',
	'authorized_key_count\t1',
	'growth_occurred\tno',
	'filesystem_size_bytes\t25757220864',
	'reason\t',
	'',
].join('\n')

const edit = (field: string, value: string) =>
	GOLDEN.split('\n').map(line => line.startsWith(`${field}\t`) ? `${field}\t${value}` : line).join('\n')

describe('the boot record projection', () => {
	test('the golden fixture parses whole, with exactly the nine written fields', () => {
		const parsed = parseHostState(GOLDEN)
		expect(parsed.kind).toBe('ok')
		if (parsed.kind !== 'ok') return

		expect(Object.keys(parsed.record).sort()).toEqual([
			'authorized_key_count',
			'dmi_vendor',
			'filesystem_size_bytes',
			'growth_occurred',
			'host_key_fingerprint',
			'hostname',
			'host_key_type',
			'reason',
			'result',
		].sort())
		expect(parsed.record.growth_occurred).toBe('no')
		expect(parsed.record.reason).toBe('')
	})

	// Turns red when someone points the App at the private Receipt, or when the
	// schema takes a major bump without this reader being reviewed.
	test('a different schema line is refused, and the found value is reported', () => {
		const parsed = parseHostState(GOLDEN.replace('ajo.hostimage.state/v1', 'ajo.firstboot.receipt/v3'))
		expect(parsed).toEqual({ kind: 'invalid', schema: 'ajo.firstboot.receipt/v3' })
	})

	// Turns red when the projection grows or loses a field without a version bump.
	test('nine lines and eleven lines are both refused', () => {
		const short = GOLDEN.split('\n').filter(line => !line.startsWith('reason\t')).join('\n')
		const long = GOLDEN.replace('reason\t', 'reason\t\nextra\tvalue')
		expect(parseHostState(short).kind).toBe('invalid')
		expect(parseHostState(long).kind).toBe('invalid')
	})

	// The security assertion. These fields are omitted from the artifact, not
	// merely from the render, so their presence means the writer started leaking.
	test('a machine_id or instance_id line makes the whole record invalid', () => {
		for (const leak of ['machine_id\tdeadbeef', 'instance_id\t123456789']) {
			expect(parseHostState(GOLDEN.replace('reason\t', `${leak}\nreason\t`)).kind).toBe('invalid')
		}
	})

	// Turns red when someone "normalizes" the tri-state into a boolean.
	test('growth_occurred accepts only yes, no and unavailable', () => {
		expect(parseHostState(edit('growth_occurred', 'yes')).kind).toBe('ok')
		expect(parseHostState(edit('growth_occurred', 'no')).kind).toBe('ok')
		for (const bad of ['true', 'false', '1']) {
			expect(parseHostState(edit('growth_occurred', bad)).kind).toBe('invalid')
		}
	})

	// The same postcondition validate_receipt's END block enforces on the host.
	test('a ready host cannot admit it never observed its own storage', () => {
		expect(parseHostState(edit('growth_occurred', 'unavailable')).kind).toBe('invalid')
		expect(parseHostState(edit('filesystem_size_bytes', 'unavailable')).kind).toBe('invalid')

		const degraded = edit('result', 'degraded')
		const both = degraded
			.replace('growth_occurred\tno', 'growth_occurred\tunavailable')
			.replace('filesystem_size_bytes\t25757220864', 'filesystem_size_bytes\tunavailable')
		expect(parseHostState(both).kind).toBe('ok')
	})

	// Turns red when a formatter creeps into the parser.
	test('filesystem_size_bytes takes a positive integer or the literal unavailable', () => {
		expect(parseHostState(edit('filesystem_size_bytes', '25757220864')).kind).toBe('ok')
		for (const bad of ['0', '-1', '24 GiB', '2.5e10', '']) {
			expect(parseHostState(edit('filesystem_size_bytes', bad)).kind).toBe('invalid')
		}
	})

	test('result outside the schema enumeration is refused', () => {
		expect(parseHostState(edit('result', 'degraded')).kind).toBe('ok')
		expect(parseHostState(edit('result', 'healthy')).kind).toBe('invalid')
	})

	// The field set is the contract, not the order the writer happens to use.
	test('a reordered file parses to the same record', () => {
		const lines = GOLDEN.split('\n')
		const swapped = [lines[0], lines[2], lines[1], ...lines.slice(3)].join('\n')
		expect(parseHostState(swapped)).toEqual(parseHostState(GOLDEN))
	})

	test('a repeated field is refused even when the line count holds', () => {
		expect(parseHostState(GOLDEN.replace('dmi_vendor\tDigitalOcean', 'hostname\tspoofed')).kind).toBe('invalid')
	})
})

// Turns red when a /proc format assumption breaks. The requirement is not that
// these parse — it is that they return undefined rather than zero, because the
// screen renders undefined as an em dash and zero as a measurement.
describe('the kernel sources', () => {
	test('meminfo yields both figures, in the kB the kernel reports', () => {
		expect(parseMeminfo('MemTotal:         501508 kB\nMemFree: 10 kB\nMemAvailable:     419280 kB\n'))
			.toEqual({ total: 501508, available: 419280 })
	})

	test('loadavg is kept verbatim, never reparsed into arithmetic', () => {
		expect(parseLoadavg('0.08 0.02 0.00 1/78 1234\n')).toEqual(['0.08', '0.02', '0.00'])
	})

	test('uptime takes field one', () => {
		expect(parseUptime('1234.56 4321.00\n')).toBe(1234.56)
	})

	test('cpuinfo counts processors', () => {
		expect(parseCpuCount('processor\t: 0\nvendor_id\t: X\n\nprocessor\t: 1\n')).toBe(2)
	})

	test('garbage yields undefined from every one of them, and never throws', () => {
		for (const parse of [parseMeminfo, parseLoadavg, parseUptime, parseCpuCount]) {
			expect(parse('')).toBeUndefined()
			expect(parse('not a proc file at all\n')).toBeUndefined()
		}
		expect(parseMeminfo('MemTotal: 100 kB\n')).toBeUndefined()
		expect(parseLoadavg('0.08 0.02\n')).toBeUndefined()
	})
})

describe('the formatters', () => {
	test('kB become whole MiB', () => {
		expect(mib(419280)).toBe(409)
	})

	test('bytes take the largest unit that keeps them above one', () => {
		expect(bytesApprox(25757220864)).toBe('24.0 GiB')
		expect(bytesApprox(60547072)).toBe('57.7 MiB')
		expect(bytesApprox(512)).toBe('512 B')
	})

	test('uptime reads the way an operator reads it', () => {
		expect(duration(45)).toBe('45s')
		expect(duration(720)).toBe('12m')
		expect(duration(15120)).toBe('4h 12m')
		expect(duration(273060)).toBe('3d 03:51')
	})
})
