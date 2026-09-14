import { expect, test } from 'vitest'
import { parseCertsState } from '../src/certs'
import * as scope from '../src/scope'

const names = ['example.test', 'test.example.test', 'staging.test.example.test', 'abc123.test.example.test', 'blog.example.test', 'test.other.test', 'too.many.test.example.test', 'testexample.test']
const record = parseCertsState([
	'schema\tajo.certs.state/v1', 'generated\t1786200000', 'result\tready', 'reason\t',
	...names.map(name => `cert\t${name}\tok\tcurrent`), '',
].join('\n'))

test('full certificate domains map to exact App bases without claiming the host certificate', () => {
	const mine = scope.certs(record, new Set(['test']), 'example.test')
	expect(mine.kind).toBe('ok')
	if (mine.kind === 'ok') expect(mine.record.certs.map(row => row.name)).toEqual([
		'test.example.test', 'staging.test.example.test', 'abc123.test.example.test',
	])
	expect(scope.certs(record, undefined, 'example.test')).toBe(record)
	const unknown = scope.certs(record, new Set(['test']))
	if (unknown.kind === 'ok') expect(unknown.record.certs).toEqual([])
})

test('certificate incidents use the same trusted domain boundary as certificate rows', () => {
	const incidents = names.map(name => ({ key: `cert:${name}`, title: 'Certificate issue', detail: '', since: 1 }))
	expect(scope.incidents(incidents, new Set(['test']), 'example.test').map(row => row.key)).toEqual([
		'cert:test.example.test', 'cert:staging.test.example.test', 'cert:abc123.test.example.test',
	])
	expect(scope.incidents(incidents, new Set(['test']))).toEqual([])
	expect(scope.incidents(incidents, undefined, 'example.test')).toBe(incidents)
})
