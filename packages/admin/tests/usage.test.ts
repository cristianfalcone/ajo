// The data-usage parser holds the writer's honesty rules: `-` is absence
// (undefined, an em dash — never a zero), coverage is a closed pair, and a
// file that deviates anywhere is invalid whole, exactly like the other
// projection parsers.

import { expect, test } from 'vitest'
import { parseUsageState } from '../src/usage'

const header = [
	'schema\tajo.data.state/v1',
	'generated\t1785756040',
	'result\tready',
	'reason\t',
]

const state = (rows: string[]) => [...header, ...rows, ''].join('\n')

test('a well-formed projection parses whole, totals and entries', () => {
	const parsed = parseUsageState(state([
		'data\tdemo\t.\t167936\t6\t1785756040\tpartial',
		'data\tdemo\tuploads\t57344\t1\t1785756039\tcomplete',
	]))

	expect(parsed.kind).toBe('ok')
	if (parsed.kind !== 'ok') return
	expect(parsed.record.rows).toHaveLength(2)
	expect(parsed.record.rows[0]).toEqual({
		app: 'demo', path: '.', bytes: 167936, items: 6, modified: 1785756040, coverage: 'partial',
	})
	expect(parsed.record.rows[1].path).toBe('uploads')
})

test('absence is undefined, never zero', () => {
	const parsed = parseUsageState(state(['data\tdemo\t.\t-\t-\t-\tpartial']))

	expect(parsed.kind).toBe('ok')
	if (parsed.kind !== 'ok') return
	expect(parsed.record.rows[0].bytes).toBeUndefined()
	expect(parsed.record.rows[0].items).toBeUndefined()
	expect(parsed.record.rows[0].modified).toBeUndefined()
})

test('zero bytes is a legal measurement, distinct from absence', () => {
	const parsed = parseUsageState(state(['data\tdemo\tempty.bin\t0\t0\t1785756040\tcomplete']))

	expect(parsed.kind).toBe('ok')
	if (parsed.kind !== 'ok') return
	expect(parsed.record.rows[0].bytes).toBe(0)
	expect(parsed.record.rows[0].items).toBe(0)
})

test('everything malformed rejects the file whole', () => {
	for (const bad of [
		'data\tdemo\t.\tNaN\t6\t1785756040\tpartial',
		'data\tdemo\t.\t100\t6\t1785756040\tmaybe',
		'data\tDemo\t.\t100\t6\t1785756040\tcomplete',
		'data\tdemo\t../escape\t100\t6\t1785756040\tcomplete',
		'data\tdemo\ta b\t100\t6\t1785756040\tcomplete',
		'row\tdemo\t.\t100\t6\t1785756040\tcomplete',
		'data\tdemo\t.\t100\t6\t1785756040',
	]) {
		expect(parseUsageState(state([bad])), bad).toMatchObject({ kind: 'invalid' })
	}
	expect(parseUsageState('schema\tsomething/else\n')).toMatchObject({ kind: 'invalid', schema: 'something/else' })
})

test('a degraded projection carries a reason and no rows', () => {
	const degraded = [
		'schema\tajo.data.state/v1',
		'generated\t1785756040',
		'result\tdegraded',
		'reason\tdata_root_missing',
		'',
	].join('\n')

	expect(parseUsageState(degraded)).toMatchObject({
		kind: 'ok',
		record: { result: 'degraded', reason: 'data_root_missing', rows: [] },
	})
	expect(parseUsageState(degraded.replace('reason\tdata_root_missing', 'reason\t'))).toMatchObject({ kind: 'invalid' })
})

test('an environment row (one dot) parses; deeper names are refused', () => {
	// The dotless rule predated D27 and invalidated the whole projection the
	// moment an environment appeared in it (live 2026-08-10).
	const dotted = parseUsageState(state(['data\tstaging.demo\t.\t1024\t1\t1785756040\tcomplete']))
	expect(dotted.kind).toBe('ok')
	if (dotted.kind === 'ok') expect(dotted.record.rows[0].app).toBe('staging.demo')

	const deep = parseUsageState(state(['data\ta.b.demo\t.\t1024\t1\t1785756040\tcomplete']))
	expect(deep.kind).toBe('invalid')
})
