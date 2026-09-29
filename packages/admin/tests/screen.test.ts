// Render missing, invalid and ready projections without inventing host state.

import { render } from 'ajo/html'
import { describe, expect, test } from 'vitest'
import Page from '../src/(app)/page'
import { parseAppsState, type AppsRecord } from '../src/apps'
import { parseHostState, type Data, type HostRecord } from '../src/host'
import { parseImagesState } from '../src/images'
import { parsePortsState } from '../src/ports'

const record = (result: string, reason: string) => [
	'schema\tajo.hostimage.state/v2',
	`result\t${result}`,
	'host_key_type\tssh-ed25519',
	'host_key_fingerprint\tSHA256:0Q6bTLrCkKPGVJDLj4C1MoWMSC0kLmqYX1Amof2fdKs',
	'hostname\tajo-server',
	'authorized_key_count\t1',
	'growth_occurred\tno',
	'filesystem_size_bytes\t25757220864',
	`reason\t${reason}`,
	'',
].join('\n')

const parse = (text: string) => {
	const parsed = parseHostState(text)
	expect(parsed.kind).toBe('ok')
	return parsed
}

const projection = (rows: string[]) => [
	'schema\tajo.apps.state/v2',
	'generated\t1753747200',
	'result\tready',
	'reason\t',
	...rows,
	'',
].join('\n')

const parseApps = (text: string) => {
	const parsed = parseAppsState(text)
	expect(parsed.kind).toBe('ok')
	return parsed
}

const data = (host: HostRecord, apps: AppsRecord = { kind: 'missing' }, live?: Data['live']): Data => ({
	host,
	apps,
	self: { name: 'a1b2c3d4e5f6', uptime: 15120, rss: 60547072 },
	memory: { total: 501508, available: 419280 },
	disk: { free: 12 * 1024 ** 3, total: 24 * 1024 ** 3 },
	load: ['0.08', '0.02', '0.00'],
	uptime: 273060,
	cpus: 1,
	live,
})

// Three ticks of the sampler, shaped exactly as the handler primes them: the
// first cpu slot is null because busy percent needs a delta to exist.
const live = (cpu: number | null = 42.1): NonNullable<Data['live']> => ({
	step: 5,
	span: 360,
	cpu: [null, 12.5, cpu],
	mem: [419280, 419300, 419200],
})

const registry = (rows: string[]) => {
	const parsed = parsePortsState([
		'schema\tajo.ports.state/v1',
		'generated\t1754500000',
		'result\tready',
		'reason\t',
		...rows,
		'',
	].join('\n'))
	expect(parsed.kind).toBe('ok')
	return parsed
}


const ready = () => data(parse(record('ready', '')), parseApps(projection([
	'app\tblog\tlocalhost/blog:v1\trunning\t2026-09-15\tUp 2 hours\t51200\t900',
	'app\tstaging.blog\tlocalhost/blog:v2\trunning\t2026-09-15\tUp 1 hour\t12800\t90',
	'app\tnotes\tlocalhost/notes:v1\texited\t2026-09-15\tExited\t-\t-',
])))
const show = (over: Partial<Data> = {}) => render(Page({ params: {}, loading: false, data: { ...ready(), ...over } }))

describe('Apps first', () => {
	test('groups environments into one row per App ahead of server diagnostics', () => {
		const html = show()
		expect(html).toContain('>Apps<')
		expect(html).toContain('>blog</a>')
		expect(html).toContain('>notes</a>')
		expect(html).toContain('2 environments')
		expect(html).not.toContain('>staging.blog</a>')
		expect(html.indexOf('aria-label="Apps"')).toBeLessThan(html.indexOf('<details'))
		expect(html).toContain('<details class=')
		expect(html).not.toMatch(/<details[^>]*\sopen(?:[\s=>])/)
	})
	test('focuses the list on opening and managing Apps', () => {
		const html = show({ operable: true })
		expect(html).toContain('href="/apps/blog"')
		expect(html).not.toMatch(/[\u2192\u2197]/)
		expect(html).not.toContain('>Restart<')
		expect(html).not.toContain('>Stop<')
		expect(html).not.toContain('>Remove<')
		expect(html).not.toContain('localhost/blog:v1')
		expect(html).not.toContain('>self<')
		expect(html).toContain('50.0 MiB')
		expect(html).toContain('>exited<')
	})
	test('distinguishes an empty App list from unavailable inventory', () => {
		expect(show({ apps: parseApps(projection([])) })).toContain('No Apps yet')
		for (const apps of [{ kind: 'missing' }, { kind: 'invalid', schema: 'unknown' }, { kind: 'ok', record: { generated: 1, result: 'degraded', reason: 'unavailable', rows: [] } }] as AppsRecord[]) {
			const html = show({ apps })
			expect(html).toContain('Apps unavailable')
			expect(html).not.toContain('No Apps yet')
		}
	})
	test('offers the Owner Apps not deployed yet and a name to set secrets for', () => {
		expect(show()).not.toContain('Not deployed yet')
		const html = show({ undeployed: ['shop'] })
		expect(html).toContain('Not deployed yet')
		expect(html).toContain('href="/apps/shop/settings/secrets"')
		expect(html).toContain('name="name"')
		expect(show({ undeployed: [] })).toContain('Set secrets')
		expect(show({ undeployed: [] })).not.toContain('aria-label="Apps not deployed yet"')
		const unknown = show({ undeployed: null })
		expect(unknown).toContain('has not confirmed which Apps wait')
		expect(unknown).toContain('Set secrets')
	})
	test('does not confuse a navigation loading frame with missing data', () => {
		for (const loading of [true, false]) {
			const html = render(Page({ params: {}, loading }))
			expect(html).toContain('aria-busy="true"')
			expect(html.match(/<h1[^>]*>[^<]*<\/h1>/g)).toEqual([expect.stringContaining('>Overview</h1>')])
			expect(html).not.toContain('Apps unavailable')
			expect(html).not.toContain('No Apps yet')
		}
	})
})

describe('App addresses', () => {
	const site = 'panel.ajo.dev'
	test('shows the generated address and requires certificate material for that exact name', () => {
		const over: Partial<Data> = { site, ports: registry(['port\tblog\t8081']) }
		for (const certs of [{ kind: 'missing' }, { kind: 'ok', record: { generated: 1, result: 'ready', reason: '', rows: [{ name: 'other.panel.ajo.dev', status: 'ok', detail: 'current' }] } }] as Data['certs'][]) {
			const html = show({ ...over, certs })
			expect(html).toContain('https://blog.panel.ajo.dev')
			expect(html).not.toContain('href="https://blog.panel.ajo.dev"')
		}
		const html = show({ ...over, certs: { kind: 'ok', record: { generated: 1, result: 'ready', reason: '', rows: [{ name: 'blog.panel.ajo.dev', status: 'ok', detail: 'current' }] } } })
		expect(html).toContain('href="https://blog.panel.ajo.dev"')
		expect(html).toContain('rel="noopener noreferrer"')
	})
	test('keeps Open when renewal failed with previous certificate material', () => {
		for (const detail of ['acme_status_1', 'no_material']) {
			const html = show({ site, ports: registry(['port\tblog\t8081']),
				certs: { kind: 'ok', record: { generated: 1, result: 'ready', reason: '', rows: [
					{ name: 'blog.panel.ajo.dev', status: 'failed', detail },
				] } } })
			expect(html.includes('href="https://blog.panel.ajo.dev"')).toBe(detail !== 'no_material')
		}
	})
	test('does not invent an address without both host name and port claim', () => {
		expect(show({ site })).not.toContain('https://')
		expect(show({ ports: registry(['port\tblog\t8081']) })).not.toContain('https://')
	})
})

describe('progressive server diagnostics', () => {
	test('keeps identity and process details available inside the closed disclosure', () => {
		const html = show()
		const visible = html.slice(0, html.indexOf('<details'))
		const details = html.slice(html.indexOf('<details'))
		expect(visible).not.toContain('host_key_fingerprint')
		expect(visible).not.toContain('a1b2c3d4e5f6')
		expect(details).toContain('SHA256:0Q6bTLrCkKPGVJDLj4C1MoWMSC0kLmqYX1Amof2fdKs')
		expect(details).toContain('Panel process a1b2c3d4e5f6')
		expect(details).toContain('Compare the fingerprint with what your ssh client printed.')
	})
	test('a scoped viewer without the Host payload sees only their Apps', () => {
		const { host: _host, self: _self, ...scoped } = ready()
		const html = render(Page({ params: {}, loading: false, data: { ...scoped, site: 'panel.ajo.dev', ports: registry(['port\tblog\t8081']) } }))
		expect(html).toContain('>blog</a>')
		expect(html).toContain('https://blog.panel.ajo.dev')
		expect(html).toContain('>Overview<')
		expect(html).toContain('1 of 2 Apps running (notes not running), alerts unavailable.')
		expect(html).not.toContain('CPU busy')
		expect(html).not.toContain('Disk free')
		expect(html).not.toContain('Server status unavailable')
		expect(html).not.toContain('<details')
	})
	test('surfaces startup problems without inventing current health', () => {
		expect(show()).not.toContain('Server needs attention')
		const html = show({ host: parse(record('degraded', 'storage_growth_failed')) })
		expect(html).toContain('Server needs attention')
		expect(html).toContain('storage_growth_failed')
		expect(html.indexOf('Server needs attention')).toBeLessThan(html.indexOf('<details'))
		expect(show({ host: { kind: 'missing' } })).toContain('Server status unavailable')
	})
	test('keeps measured charts and their SVG namespace, without inventing empty charts', () => {
		const html = show({ live: live() })
		expect(html.match(/data-slot="chart-line"/g)).toHaveLength(2)
		expect(html.match(/xmlns="http:\/\/www.w3.org\/2000\/svg"/g)).toHaveLength(2)
		expect(html).toContain('42.1%')
		expect(show()).not.toContain('<svg')
		expect(show()).not.toMatch(/\d+(?:\.\d+)?%/)
	})
})

describe('health on arrival', () => {
	const running = parseApps(projection(['app\tblog\tlocalhost/blog:v1\trunning\t2026-09-15\tUp 2 hours\t51200\t900']))

	test('says in one line whether all is well, and shows the metrics without a click', () => {
		const well = show({ apps: running, alerts: { ran: 1, incidents: [] } })
		const visible = well.slice(0, well.indexOf('<details'))
		expect(visible).toContain('>Healthy<')
		expect(visible).toContain('ajo-server, up 3d 03:51. 1 of 1 App running, no alerts.')
		expect(well.match(/<h1[^>]*>[^<]*<\/h1>/g)).toEqual([expect.stringContaining('>Overview</h1>')])
		expect(visible).toContain('CPU busy')
		const alerted = show({ apps: running, alerts: { ran: 1, incidents: [{ key: 'disk', title: 'Disk almost full', detail: '92%', since: 1 }] } })
		expect(alerted).toContain('Needs attention')
		expect(alerted).toContain('1 alert needs attention.')
		// A named scroll region: a phone scrolls it sideways from the keyboard.
		expect(alerted).toMatch(/role="region"[^>]*aria-label="Active alerts"|aria-label="Active alerts"[^>]*role="region"/)
	})

	// The watchdog opens an incident for an App that stops without the
	// operator's stop and holds it until the App runs again: an App without
	// one was stopped on purpose, and a stop on purpose is not a problem.
	test('names an App the operator stopped without counting it against health', () => {
		const html = show({ alerts: { ran: 1, incidents: [] } })
		expect(html).toContain('>Healthy<')
		expect(html).toContain('1 of 2 Apps running (notes stopped), no alerts.')
		expect(html.slice(html.indexOf('>Apps running<'))).toContain('notes stopped')
	})

	test('counts an App the watchdog calls down, and claims nothing without the watchdog', () => {
		const down = show({ alerts: { ran: 1, incidents: [{ key: 'app:notes', title: 'App notes is down', detail: '', since: 1 }] } })
		expect(down).toContain('Needs attention')
		expect(down).toContain('1 of 2 Apps running (notes down), 1 alert needs attention.')
		const blind = show()
		expect(blind).toContain('Needs attention')
		expect(blind).toContain('1 of 2 Apps running (notes not running), alerts unavailable.')
	})

	test('shows the disk the alert watches in the third panel, as the Dashboard screen does', () => {
		const html = show()
		expect(html.indexOf('Memory available')).toBeLessThan(html.indexOf('Disk free'))
		expect(html.indexOf('Disk free')).toBeLessThan(html.indexOf('>Apps running<'))
		expect(html).toContain('12.0 GiB')
		expect(html).toContain('of 24.0 GiB')
		expect(html).not.toContain('>Load<')
		expect(show({ disk: undefined })).toMatch(/Disk free[\s\S]*?\u2014/)
	})
})

describe('recent deploys and host activity', () => {
	const images = parseImagesState([
		'schema\tajo.images.state/v1',
		'generated\t1754500000',
		'result\tready',
		'reason\t',
		'image\tlocalhost/blog\tv1\tsha256:aa\t2026-09-20 10:00:00 +0000 UTC\t40 MB',
		'image\tlocalhost/blog\tv2\tsha256:bb\t2026-09-22 10:00:00 +0000 UTC\t41 MB',
		'image\tlocalhost/notes\tv1\tsha256:cc\t2026-09-21 09:30:00 +0000 UTC\t42 MB',
		'',
	].join('\n'))

	test('lists the newest versions first and marks the one running', () => {
		const html = show({ images })
		const list = html.slice(html.indexOf('aria-label="Recent deploys"'))
		expect(list.indexOf('v2')).toBeLessThan(list.indexOf('notes'))
		expect(list).toContain('2026-09-22 10:00 UTC')
		expect(list).toContain('2026-09-20 10:00 UTC, running')
		expect(show()).toContain('The host has not listed its App versions yet.')
	})

	test('tails the host operations as log lines, oldest first', () => {
		const html = show({ ops: [
			{ id: 'b', kind: 'ops', target: 'notes', state: 'succeeded', detail: 'completed', generated: 1758900060, operation: 'activate', version: 'v2' },
			{ id: 'a', kind: 'ops', target: 'notes', state: 'succeeded', detail: 'completed', generated: 1758900000, operation: 'stop' },
		] })
		const log = html.slice(html.indexOf('<pre'), html.indexOf('</pre>'))
		expect(log).toContain('aria-label="Host activity"')
		expect(log.indexOf('stop  notes')).toBeLessThan(log.indexOf('activate  notes v2  succeeded (completed)'))
		expect(show()).toContain('Nothing yet. Starting, stopping or activating an App shows here.')
	})
})
