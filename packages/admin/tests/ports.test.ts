// The port registry parser fails closed like every projection parser, and the
// URL helper derives — never guesses. Most assertions here guard the two ways
// this file could start lying: a registry with a contradiction picking a
// winner, and a URL rendered for a name the host never earned.

import { describe, expect, test } from 'vitest'
import { publicName } from '../src/host'
import { linkStateOf, parsePortsState, urlOf, PORTS_SCHEMA } from '../src/ports'
import type { CertsRecord } from '../src/certs'

const projection = (rows: string[], over: Partial<Record<'schema' | 'generated' | 'result' | 'reason', string>> = {}) => [
	`schema\t${over.schema ?? PORTS_SCHEMA}`,
	`generated\t${over.generated ?? '1754500000'}`,
	`result\t${over.result ?? 'ready'}`,
	`reason\t${over.reason ?? ''}`,
	...rows,
	'',
].join('\n')

describe('the golden file', () => {
	test('a ready registry parses whole', () => {
		const parsed = parsePortsState(projection([
			'port\tadmin\t8080',
			'port\tblog\t8081',
		]))

		expect(parsed).toEqual({
			kind: 'ok',
			record: {
				generated: 1754500000,
				result: 'ready',
				reason: '',
				ports: [
					{ app: 'admin', port: 8080 },
					{ app: 'blog', port: 8081 },
				],
			},
		})
	})

	// An environment is an App whose name has a dot: the registry holds it like
	// any name, and the URL derives the same way.
	test('an environment claim parses like any name', () => {
		const parsed = parsePortsState(projection([
			'port\tblog\t8081',
			'port\tstaging.blog\t8082',
		]))

		expect(parsed.kind).toBe('ok')
		expect(parsed.kind === 'ok' && parsed.record.ports[1]).toEqual({ app: 'staging.blog', port: 8082 })
	})

	test('a registry with no claims yet is legal and empty', () => {
		const parsed = parsePortsState(projection([]))

		expect(parsed.kind).toBe('ok')
		expect(parsed.kind === 'ok' && parsed.record.ports).toEqual([])
	})

	test('a degraded registry carries its reason and no rows', () => {
		const parsed = parsePortsState(projection([], { result: 'degraded', reason: 'lock_timeout' }))

		expect(parsed.kind).toBe('ok')
		expect(parsed.kind === 'ok' && parsed.record.reason).toBe('lock_timeout')
	})
})

describe('what the parser refuses', () => {
	const invalid = (text: string) => {
		const parsed = parsePortsState(text)
		expect(parsed.kind).toBe('invalid')
		return parsed
	}

	test('a different schema is a different contract, and the schema is reported', () => {
		const parsed = invalid(projection([], { schema: 'ajo.ports.state/v2' }))
		expect(parsed.kind === 'invalid' && parsed.schema).toBe('ajo.ports.state/v2')
	})

	test('a file that does not start with a schema line reports what stood there', () => {
		const parsed = invalid('port\tadmin\t8080\n')
		expect(parsed.kind === 'invalid' && parsed.schema).toBe('port\tadmin\t8080')
	})

	test('header order is the contract: a reordered header is a changed writer', () => {
		invalid([
			`schema\t${PORTS_SCHEMA}`,
			'result\tready',
			'generated\t1754500000',
			'reason\t',
			'',
		].join('\n'))
	})

	test('generated must be a positive epoch, never zero or prose', () => {
		invalid(projection([], { generated: '0' }))
		invalid(projection([], { generated: 'now' }))
	})

	test('the result vocabulary is closed, and reason must match it', () => {
		invalid(projection([], { result: 'fine' }))
		invalid(projection([], { result: 'ready', reason: 'but' }))
		invalid(projection([], { result: 'degraded' }))
	})

	test('a degraded registry claiming ports would be claiming and failing at once', () => {
		invalid(projection(['port\tadmin\t8080'], { result: 'degraded', reason: 'lock_timeout' }))
	})

	test('rows are exactly three fields tagged port', () => {
		invalid(projection(['claim\tadmin\t8080']))
		invalid(projection(['port\tadmin']))
		invalid(projection(['port\tadmin\t8080\textra']))
	})

	test('an App name outside the deploy alphabet never parses', () => {
		invalid(projection(['port\tAdmin\t8080']))
		invalid(projection(['port\t-blog\t8081']))
		invalid(projection(['port\tblog-\t8081']))
	})

	// One dot at most, every segment a valid label — the same shape
	// port-claim enforces where names are born.
	test('a dotted name is one environment deep, with clean segments', () => {
		invalid(projection(['port\ta.b.blog\t8081']))
		invalid(projection(['port\t.blog\t8081']))
		invalid(projection(['port\tblog.\t8081']))
		invalid(projection(['port\tstaging..blog\t8081']))
		invalid(projection(['port\tstaging.-blog\t8081']))
	})

	test('a port outside the closed range is drift, not a claim', () => {
		invalid(projection(['port\tblog\t8079']))
		invalid(projection(['port\tblog\t8100']))
		invalid(projection(['port\tblog\t9080']))
		invalid(projection(['port\tblog\tauto']))
	})

	// The whole point of the registry is one port per name for life. A file
	// contradicting that is not partially usable — picking either row would
	// be the parser resolving a dispute only the host can.
	test('a duplicate App or a duplicate port rejects the whole file', () => {
		invalid(projection(['port\tblog\t8081', 'port\tblog\t8082']))
		invalid(projection(['port\tblog\t8081', 'port\ttienda\t8081']))
	})
})

describe('the URL is derived, never guessed', () => {
	test('the App on the host port is served by the host name itself', () => {
		expect(urlOf('admin', 8080, 'canary.ajo.dev')).toBe('https://canary.ajo.dev')
	})

	test('every other App rides its name under the host (the app\'s name derives its URL)', () => {
		expect(urlOf('blog', 8081, 'canary.ajo.dev')).toBe('https://blog.canary.ajo.dev')
	})

	test('an environment rides its composed name the same way', () => {
		expect(urlOf('staging.blog', 8082, 'canary.ajo.dev')).toBe('https://staging.blog.canary.ajo.dev')
	})

	test('either half unknown means no URL at all', () => {
		expect(urlOf('blog', undefined, 'canary.ajo.dev')).toBeUndefined()
		expect(urlOf('blog', 8081, undefined)).toBeUndefined()
	})
})

describe('the public-name rule the URLs ride', () => {
	// One predicate for every use of the name — the ceremony's rpId, APP_URL,
	// and the panel's URLs — so they can never disagree about what a name is.
	test('a dotted lowercase name passes', () => {
		expect(publicName('canary.ajo.dev')).toBe('canary.ajo.dev')
	})

	test('a flat name (QEMU fixture, bare test host) never becomes a URL', () => {
		expect(publicName('ajo-server')).toBeUndefined()
	})

	test('empty labels and edge dashes are not a name at all', () => {
		expect(publicName('canary..ajo.dev')).toBeUndefined()
		expect(publicName('-canary.ajo.dev')).toBeUndefined()
		expect(publicName('canary-.ajo.dev')).toBeUndefined()
		expect(publicName(undefined)).toBeUndefined()
	})
})

describe('the link goes live only when the name serves', () => {
	// The certs projection is the host's own word for the last mile: vhost
	// rendered, certificate issued. Until it speaks for a name, the URL is
	// words, not a door — the deploy window used to hand out links to
	// nothing (live 2026-08-10).
	const certsOf = (rows: { name: string; status: 'ok' | 'failed'; detail: string }[]): CertsRecord => ({
		kind: 'ok',
		record: { generated: 1754500000, result: 'ready', reason: '', certs: rows },
	})

	test('an issued name links', () => {
		const certs = certsOf([{ name: 'blog.canary.ajo.dev', status: 'ok', detail: 'current' }])
		expect(linkStateOf('blog', 8081, 'canary.ajo.dev', certs)).toBe('ready')
	})

	test('a name the host has never issued for is arriving', () => {
		expect(linkStateOf('blog', 8081, 'canary.ajo.dev', certsOf([]))).toBe('arriving')
	})

	test('a failed renewal with older material still links — that story belongs to alerts', () => {
		const certs = certsOf([{ name: 'blog.canary.ajo.dev', status: 'failed', detail: 'acme_status_500' }])
		expect(linkStateOf('blog', 8081, 'canary.ajo.dev', certs)).toBe('ready')
	})

	test('no material means nothing behind the name: arriving', () => {
		const certs = certsOf([{ name: 'blog.canary.ajo.dev', status: 'failed', detail: 'no_material' }])
		expect(linkStateOf('blog', 8081, 'canary.ajo.dev', certs)).toBe('arriving')
	})

	test('the App on the host port is judged by the host name itself', () => {
		const certs = certsOf([{ name: 'canary.ajo.dev', status: 'ok', detail: 'current' }])
		expect(linkStateOf('admin', 8080, 'canary.ajo.dev', certs)).toBe('ready')
		expect(linkStateOf('admin', 8080, 'canary.ajo.dev', certsOf([]))).toBe('arriving')
	})

	test('an environment is judged by its composed name', () => {
		const certs = certsOf([{ name: 'staging.blog.canary.ajo.dev', status: 'ok', detail: 'renewed' }])
		expect(linkStateOf('staging.blog', 8082, 'canary.ajo.dev', certs)).toBe('ready')
	})

	test('without a readable projection there is no word either way', () => {
		// A host from before the projection serves names it cannot attest:
		// unknown keeps the link live instead of an arriving that never clears.
		expect(linkStateOf('blog', 8081, 'canary.ajo.dev', { kind: 'missing' })).toBe('unknown')
		expect(linkStateOf('blog', 8081, 'canary.ajo.dev', { kind: 'invalid', schema: 'x' })).toBe('unknown')
	})
})
