// The sampling arithmetic, held to the same standard as the projection
// parsers: absence over fabrication. A counter that cannot support the claim
// yields undefined, and a missing sample stays a gap in the drawn path —
// these tests exist to catch either one degrading into a zero or a spike.

import { describe, expect, test } from 'vitest'
import { cpuBusy, parseCpuStat, ring, sparkPath, type CpuSample } from '../src/metrics'

describe('parseCpuStat', () => {
	// A real aggregate line: ten fields, guest time in the last two. Idle is
	// idle plus iowait; the total stops after steal, because guest and
	// guest_nice are already counted inside user and nice.
	test('reads the aggregate cpu line, idle plus iowait over the eight-field total', () => {
		const text = 'cpu  10132153 290696 3084719 46828483 16683 0 25195 175628 12345 67\ncpu0 1 2 3 4 5 6 7 8 9 0\n'
		expect(parseCpuStat(text)).toEqual({
			idle: 46828483 + 16683,
			total: 10132153 + 290696 + 3084719 + 46828483 + 16683 + 0 + 25195 + 175628,
		})
	})

	test.each([
		['an empty file', ''],
		['a per-cpu line where the aggregate should be', 'cpu0 1 2 3 4 5 6 7 8'],
		['a different file entirely', 'intr 12345 0 1'],
		['a truncated line', 'cpu 1 2 3'],
		['a non-numeric counter', 'cpu 1 2 x 4 5'],
		['a negative counter', 'cpu 1 2 -3 4 5'],
	])('refuses %s', (_name, text) => {
		expect(parseCpuStat(text)).toBeUndefined()
	})
})

describe('cpuBusy', () => {
	const at = (idle: number, total: number): CpuSample => ({ idle, total })

	test('derives busy percent from the delta, one decimal', () => {
		expect(cpuBusy(at(100, 200), at(150, 300))).toBe(50)
		expect(cpuBusy(at(0, 0), at(1, 3))).toBe(66.7)
	})

	test('no elapsed ticks is absence, not a division by zero', () => {
		expect(cpuBusy(at(100, 200), at(100, 200))).toBeUndefined()
	})

	// A restarted sampler, a rolled-over counter: either way the delta is a
	// lie, and a lie must render as an em dash, never as a 100% spike.
	test('a counter that went backwards is absence, never a spike', () => {
		expect(cpuBusy(at(150, 300), at(100, 200))).toBeUndefined()
		expect(cpuBusy(at(100, 200), at(180, 210))).toBeUndefined()
	})

	test('fully idle and fully busy stay inside the scale', () => {
		expect(cpuBusy(at(100, 200), at(200, 300))).toBe(0)
		expect(cpuBusy(at(100, 200), at(100, 300))).toBe(100)
	})
})

describe('ring', () => {
	test('keeps the newest values in order once past capacity, nulls included', () => {
		const samples = ring(3)
		for (const value of [1, 2, null, 4, 5]) samples.push(value)
		expect(samples.values()).toEqual([null, 4, 5])
	})

	test('values() is a copy, not a window into the ring', () => {
		const samples = ring(2)
		samples.push(1)
		const snapshot = samples.values()
		samples.push(2)
		expect(snapshot).toEqual([1])
	})
})

describe('sparkPath', () => {
	// A young ring still draws a line across the panel: the caption names the
	// window the ring holds, so the width is that window, not the capacity.
	test('spreads the samples it holds across the whole viewBox', () => {
		expect(sparkPath([0, 10], [0, 10], 360, 40)).toBe('M0 40L359 0')
		expect(sparkPath([0, 10, 5], [0, 10], 360, 40)).toBe('M0 40L179.5 0L359 20')
	})

	test('a lone sample is a dot at the right edge, where now is', () => {
		expect(sparkPath([5], [0, 10], 360, 40)).toBe('M359 20L359 20')
	})

	test('a null breaks the path: a gap renders as a gap, never as a bridge', () => {
		expect(sparkPath([0, 10, null, 10, 0], [0, 10], 5, 40)).toBe('M0 40L1 0M3 0L4 40')
	})

	// A reading between two failed ones is still a measurement. It closes onto
	// itself — a zero-length segment the round linecap paints as a dot — so a
	// flapping source degrades to a dotted line instead of a blank chart.
	test('a point with no neighbour becomes a dot, not silence', () => {
		expect(sparkPath([null, 1, null], [0, 1], 10, 40)).toBe('M4.5 0L4.5 0')
		expect(sparkPath([0, 10, null, 10], [0, 10], 4, 40)).toBe('M0 40L1 0M3 0L3 0')
	})

	// NaN and Infinity are number-typed but they are not measurements; treating
	// them as missing keeps one poisoned slot from voiding the whole line with
	// an invalid `d` attribute.
	test('a non-finite value is a gap, never an invalid path', () => {
		expect(sparkPath([NaN, 5, 6], [0, 10], 3, 40)).toBe('M1 20L2 16')
		expect(sparkPath([Infinity, 5, 6], [0, 10], 3, 40)).toBe('M1 20L2 16')
	})

	test('nothing measured renders nothing: empty or all null', () => {
		expect(sparkPath([], [0, 1], 10, 40)).toBe('')
		expect(sparkPath([null, null], [0, 1], 10, 40)).toBe('')
	})

	test('a domain with no extent refuses to scale', () => {
		expect(sparkPath([1, 2], [0, 0], 10, 40)).toBe('')
		expect(sparkPath([1, 2], [5, 5], 10, 40)).toBe('')
	})

	test('an outlier is clamped to the edge, never escaping the viewBox', () => {
		expect(sparkPath([50, 200], [0, 100], 2, 40)).toBe('M0 20L1 0')
		expect(sparkPath([50, -10], [0, 100], 2, 40)).toBe('M0 20L1 40')
	})

	test('more values than the span keeps only the newest window', () => {
		expect(sparkPath([9, 9, 0, 10], [0, 10], 2, 40)).toBe('M0 40L1 0')
	})
})
