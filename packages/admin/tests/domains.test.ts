import { expect, test } from 'vitest'
import { domainApp, domainName, domainRequest, parseDomainsState, DOMAINS_SCHEMA } from '../src/domains'
import type { DomainRequest } from '../src/domains'

const now = 1800000000
const request: DomainRequest = { id: 'a'.repeat(32), operation: 'add', app: 'blog', domain: 'blog.example.test' }
const state = (rows = ['domain\tblog\tblog.example.test\tfalse\ttxt_required']) => [`schema\t${DOMAINS_SCHEMA}`, `generated\t${now}`, 'result\tready', 'reason\t', ...rows].join('\n')

test('production names and DNS labels are canonical without normalization', () => {
	for (const value of ['blog', 'a', 'a'.repeat(32)]) expect(domainApp(value)).toBe(true)
	for (const value of ['admin', 'host', 'ops', 'backup', 'bkp', 'staging.blog', 'abc.blog', '-blog', 'blog-', 'Blog', 'a'.repeat(33), [], undefined]) expect(domainApp(value)).toBe(false)
	for (const value of ['example.test', `${'a'.repeat(63)}.test`, 'xn--caf-dma.test']) expect(domainName(value)).toBe(true)
	for (const value of ['localhost', 'Example.test', '.example.test', 'example..test', 'example.test.', '-example.test', 'example-.test', 'example.test:443', 'example.test/path', `${'a'.repeat(64)}.test`, `${'a.'.repeat(127)}a`, [], undefined]) expect(domainName(value)).toBe(false)
	for (const value of [{ ...request, id: '../receipt' }, { ...request, id: 'a'.repeat(65) }, { ...request, operation: ['add'] }, { ...request, app: ['blog'] }]) expect(domainRequest(value)).toBe(false)
})

test('projection accepts exact unique rows and one optional LF', () => {
	const parsed = parseDomainsState(state())
	expect(parsed).toEqual({ kind: 'ok', record: { generated: now, result: 'ready', reason: '', rows: [{ app: 'blog', name: 'blog.example.test', active: false, detail: 'txt_required' }] } })
	expect(parseDomainsState(state() + '\n')).toEqual(parsed)
	expect(parseDomainsState(state([]))).toEqual({ kind: 'ok', record: { generated: now, result: 'ready', reason: '', rows: [] } })
})

test('projection refuses framing, partial rows, extra fields, duplicate domain ownership and unsafe integers', () => {
	for (const text of [state() + '\n\n', state().replaceAll('\n', '\r\n'), state().replace('result\tready', 'result\tdegraded'), state().replace('reason\t', 'reason\terror'), state().replace(String(now), '9007199254740992'), state().replace('false', '1'), state() + '\textra', state(['domain\tblog\tblog.example.test\tfalse']), state(['domain\tblog\tblog.example.test\tfalse\ttxt_required', 'domain\tshop\tblog.example.test\tfalse\ttxt_required']), state(Array.from({ length: 153 }, (_, i) => `domain\ta${i}\ta${i}.test\tfalse\ttxt_required`))]) {
		expect(parseDomainsState(text).kind, text).toBe('invalid')
	}
	for (let count = 0; count < 4; count++) expect(parseDomainsState(state().split('\n').slice(0, count).join('\n')).kind).toBe('invalid')
})

test('allows multiple globally unique custom domains for one App',()=>{const text=['schema\tajo.domains.state/v1','generated\t'+now,'result\tready','reason\t','domain\tblog\tone.test\ttrue\tactive','domain\tblog\ttwo.test\tfalse\ttxt_required'].join('\n');const parsed=parseDomainsState(text);expect(parsed.kind).toBe('ok');if(parsed.kind==='ok')expect(parsed.record.rows.map(row=>row.name)).toEqual(['one.test','two.test'])})
