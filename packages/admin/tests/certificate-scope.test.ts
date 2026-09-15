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


test('custom certificates require active exact App/domain associations and never claim the host namespace', async () => {
	const { parseDomainsState } = await import('../src/domains')
	const domains = parseDomainsState(['schema\tajo.domains.state/v1', 'generated\t1786200000', 'result\tready', 'reason\t',
		'domain\ttest\tcustom.test\ttrue\tactive', 'domain\tblog\tforeign.test\ttrue\tactive', 'domain\tpending\tpending.test\tfalse\ttxt_required',
	].join('\n'))
	const custom = ['custom.test', 'www.custom.test', 'custom.test.evil', 'foreign.test', 'pending.test', 'example.test']
	const all = parseCertsState(['schema\tajo.certs.state/v1', 'generated\t1786200000', 'result\tready', 'reason\t', ...custom.map(name => `cert\t${name}\tok\tcurrent`)].join('\n'))
	const mine = scope.certs(all, new Set(['test', 'pending']), 'example.test', domains)
	if (mine.kind !== 'ok') throw new Error('Expected certs')
	expect(mine.record.certs.map(row => row.name)).toEqual(['custom.test'])
	const incidents = custom.map(name => ({ key: `cert:${name}`, title: 'Issue', detail: '', since: 1 }))
	expect(scope.incidents(incidents, new Set(['test', 'pending']), 'example.test', domains).map(row => row.key)).toEqual(['cert:custom.test'])
	for (const record of [{ kind: 'missing' as const }, { kind: 'invalid' as const, schema: 'foreign' }]) {
		const hidden = scope.certs(all, new Set(['test']), 'example.test', record)
		if (hidden.kind === 'ok') expect(hidden.record.certs).toEqual([])
	}
	const collision = parseDomainsState(['schema\tajo.domains.state/v1', 'generated\t1786200000', 'result\tready', 'reason\t', 'domain\ttest\texample.test\ttrue\tactive', 'domain\tother\tblog.example.test\ttrue\tactive'].join('\n'))
	const host = scope.certs(record, new Set(['test', 'other']), 'example.test', collision)
	if (host.kind === 'ok') expect(host.record.certs.map(row => row.name)).not.toContain('example.test')
	if (host.kind === 'ok') expect(host.record.certs.map(row => row.name)).not.toContain('blog.example.test')
})
