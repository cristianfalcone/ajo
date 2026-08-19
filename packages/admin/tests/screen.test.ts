// The screen renders three data states and must tell the truth in all of them.
// Each assertion names the regression it exists to catch; most of them guard
// against the page becoming reassuring, which is the failure mode this design
// was written to prevent.

import { render } from 'ajo/html'
import { describe, expect, test } from 'vitest'
import Page from '../src/(app)/page'
import { parseAppsState, type AppsRecord } from '../src/apps'
import { parseHostState, type Data, type HostRecord } from '../src/host'
import { parsePortsState } from '../src/ports'

const record = (result: string, reason: string) => [
	'schema\tajo.hostimage.state/v1',
	`result\t${result}`,
	'host_key_type\tssh-ed25519',
	'host_key_fingerprint\tSHA256:0Q6bTLrCkKPGVJDLj4C1MoWMSC0kLmqYX1Amof2fdKs',
	'dmi_vendor\tDigitalOcean',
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
	load: ['0.08', '0.02', '0.00'],
	uptime: 273060,
	cpus: 1,
	live,
})

const screen = (host: HostRecord, apps?: AppsRecord, live?: Data['live']) =>
	render(Page({ params: {}, loading: false, data: data(host, apps, live) }))

const READY = screen(parse(record('ready', '')))
const DEGRADED = screen(parse(record('degraded', 'storage_growth_failed')))
const MISSING = screen({ kind: 'missing' })

// Three ticks of the sampler, shaped exactly as the handler primes them: the
// first cpu slot is null because busy percent needs a delta to exist.
const live = (cpu: number | null = 42.1): NonNullable<Data['live']> => ({
	step: 5,
	span: 360,
	cpu: [null, 12.5, cpu],
	mem: [419280, 419300, 419200],
	load: [0.08, 0.1, 0.09],
})

const LIVE = screen(parse(record('ready', '')), undefined, live())

const REPORTED = screen(parse(record('ready', '')), parseApps(projection([
	'app\tadmin\tlocalhost/admin:deploy\trunning\t2026-07-28 12:00:00 +0000 UTC\tUp 2 hours\t60484\t12345',
	'app\tdemo\tlocalhost/demo:deploy\texited\t2026-07-28 10:00:00 +0000 UTC\tExited (0) 3 hours ago\t-\t-',
])))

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

// The registry beside a host that has a public name: the one arrangement in
// which the panel is allowed to print an address it vouches for.
const named = (hostname: string) => render(Page({
	params: {},
	loading: false,
	data: {
		...data(
			parse(record('ready', '').replace('hostname\tajo-server', `hostname\t${hostname}`)),
			parseApps(projection([
				'app\tadmin\tlocalhost/admin:deploy\trunning\t2026-07-28 12:00:00 +0000 UTC\tUp 2 hours\t60484\t12345',
				'app\tblog\tlocalhost/blog:v1754500000\trunning\t2026-08-07 10:00:00 +0000 UTC\tUp 1 hour\t51200\t900',
			])),
		),
		ports: registry(['port\tadmin\t8080', 'port\tblog\t8081']),
	},
}))

const NAMED = named('canary.ajo.dev')

const ALL: [string, string][] = [['ready', READY], ['degraded', DEGRADED], ['missing', MISSING]]

describe('what the screen says about the host', () => {
	// Turns red when someone reintroduces a success banner. An alert
	// congratulating a host on being normal is noise.
	test('a healthy host gets no banner at all', () => {
		expect(READY).not.toContain('data-slot="alert-title"')
	})

	// Turns red when a reason-to-English mapping layer is added.
	test('a degraded host shows its reason verbatim, uninterpreted', () => {
		expect(DEGRADED).toContain('data-slot="alert-title"')
		expect(DEGRADED).toContain('First boot degraded')
		expect(DEGRADED).toContain('storage_growth_failed')
	})

	// Turns red when absence starts rendering as 0 or as an empty string.
	test('no record means an em dash everywhere, never a zero', () => {
		expect(MISSING).toContain('No boot record')
		expect(MISSING).toContain('host identity unavailable')
		expect(MISSING).not.toContain('ajo-server')
		expect(MISSING).not.toContain('25757220864')
		// Nine record fields plus the root-filesystem metric.
		expect(MISSING.match(/—/g)?.length ?? 0).toBeGreaterThanOrEqual(10)
	})

	// Turns red when the tri-state gets mapped to a boolean or an icon.
	test('growth_occurred renders as the literal the host wrote', () => {
		expect(READY).toContain('>no<')
		expect(READY).not.toContain('>false<')
		expect(READY).not.toContain('>true<')
	})

	test('the result chip prints the literal result string, never a verdict', () => {
		expect(READY).toContain('>ready<')
		expect(DEGRADED).toContain('>degraded<')
		for (const [state, html] of ALL) expect(html, state).not.toContain('>healthy<')
		// No chip at all when there is nothing to report.
		expect(MISSING).not.toContain('>unknown<')
	})
})

describe('what the screen refuses to say', () => {
	// The brief bans the literal string `Deploy` alongside the onboarding copy,
	// but it also specifies a Section 6 row labelled Deploy whose whole point is
	// that deploy does not exist here. Both cannot hold. The assertion is written
	// against what the ban protects -- a fake control -- rather than the word:
	// no <button> is rendered at all, and the only anchor is the reload link.
	test('no onboarding copy anywhere', () => {
		for (const [state, html] of ALL) {
			for (const banned of ['nothing deployed', 'no apps yet', 'coming soon', 'get started']) {
				expect(html.toLowerCase(), `${state}: ${banned}`).not.toContain(banned)
			}
		}
	})

	// The reload control died with the shell: every number arrives by push and
	// the topbar's freshness chip reports the stream's health. The page itself
	// now renders zero controls — no button, no anchor; navigation belongs to
	// the layout, which has its own suite.
	test('no control that cannot work: the page renders no button and no anchor at all', () => {
		for (const [state, html] of ALL) {
			expect(html, state).not.toContain('<button')
			expect([...html.matchAll(/<a\s/g)].length, state).toBe(0)
			expect(html, state).not.toContain('Reload')
		}
	})

	// ajo/html drops every set:* key during SSR. This page attaches no handlers
	// of its own — the live channel is the kit's, not a control's — so any
	// onclick or set:* in the HTML would be a control that renders dead.
	test('nothing is wired to an event that will never fire', () => {
		for (const [state, html] of ALL) {
			expect(html, state).not.toContain('onclick')
			expect(html, state).not.toContain('set:')
		}
	})

	// Turns red when a value for either identity field reaches the render. They
	// are omitted from the projection artifact, so the only legal appearance is
	// as a withheld row -- which is how the omission stays legible.
	test('machine_id and instance_id appear only where they are declared withheld', () => {
		for (const [state, html] of ALL) {
			const mentions = html.split('<tr').filter(row => row.includes('machine_id') || row.includes('instance_id'))
			expect(mentions.length, state).toBeGreaterThan(0)
			for (const row of mentions) expect(row, state).toContain('withheld')
		}
	})

	// Written when every number on the page was a host literal, which made any
	// percentage a fabrication by definition. The sampler changed that: CPU busy
	// is measured, the delta of two /proc/stat readings. The guard now pins the
	// only legal source — without live data the ban stays absolute, and with it
	// the one percentage on the whole page is the CPU readout.
	test('no synthesized health verdict and no percentage the host did not measure', () => {
		for (const [state, html] of ALL) {
			expect(html, state).not.toMatch(/\d+(\.\d+)?%/)
		}
		expect(LIVE.match(/\d+(\.\d+)?%/g)).toEqual(['42.1%'])
	})
})

describe('the live row', () => {
	// The playa chart family cannot enter this bundle (it carries a positioner
	// the budget bans), so the sparkline is this page's own path wearing the
	// family's data-slots to inherit the preset's animation CSS. If these slots
	// drift, the charts silently stop animating — that is what this pins.
	test('three sparklines wear the chart slots over this page\'s own path', () => {
		expect([...LIVE.matchAll(/data-slot="chart-line"/g)].length).toBe(3)
		expect([...LIVE.matchAll(/<path fill="none"/g)].length).toBe(3)
		expect(LIVE).toContain('vector-effect="non-scaling-stroke"')
	})

	// ajo creates elements with `h.xmlns ?? parent namespace`. A sparkline
	// first created by a client re-render — the standard path while the rings
	// are young — would land in the XHTML namespace without this attribute:
	// present in the DOM, never painted, and invisible to every SSR test.
	test('the svg declares its namespace, or client re-renders never paint it', () => {
		expect([...LIVE.matchAll(/<svg xmlns="http:\/\/www\.w3\.org\/2000\/svg"/g)].length).toBe(3)
	})

	// Turns red when the caption goes back to reporting the ring's capacity.
	// Three samples of five seconds are fifteen seconds of history; a process
	// this young must say so, not claim the half hour it might hold one day.
	test('the caption reports the window actually held, not the ring capacity', () => {
		expect(LIVE).toContain('last 15s')
		expect(LIVE).toContain('5 s samples')
		expect(LIVE).not.toContain('last 30')
	})

	test('rings with nothing measured get no caption describing absent charts', () => {
		const empty = screen(parse(record('ready', '')), undefined, {
			step: 5,
			span: 360,
			cpu: [null, null],
			mem: [null, null],
			load: [null, null],
		})
		expect(empty).not.toContain('Sparklines')
		expect(empty).not.toContain('<svg')
	})

	// Turns red when the chart becomes decoration: an empty frame drawn for
	// data that does not exist would be the axis-and-grid version of a zero.
	test('without live data there is no chart at all, not an empty frame', () => {
		for (const [state, html] of ALL) {
			expect(html, state).not.toContain('data-slot="chart"')
			expect(html, state).not.toContain('<svg')
		}
	})

	test('a sampler that cannot answer renders an em dash, never a stale figure', () => {
		const blind = screen(parse(record('ready', '')), undefined, live(null))
		expect(blind).not.toMatch(/\d+(\.\d+)?%/)
	})
})

describe('the inventory', () => {
	// Turns red when the self row becomes conditional on the projection. The row
	// is true by construction: the process rendering it is serving this page.
	test('exactly one self row when the projection is absent, in every data state', () => {
		for (const [state, html] of ALL) {
			expect([...html.matchAll(/>self</g)].length, state).toBe(1)
			expect([...html.matchAll(/>running</g)].length, state).toBe(1)
			expect(html, state).toContain('a1b2c3d4e5f6')
		}
	})

	// The reported inventory renders what podman said, verbatim: the state chip
	// is the literal podman state and the Up cell is the literal status text.
	test('reported apps appear beside the self row, states uninterpreted', () => {
		expect([...REPORTED.matchAll(/>self</g)].length).toBe(1)
		expect([...REPORTED.matchAll(/>running</g)].length).toBe(2)
		expect(REPORTED).toContain('>admin<')
		expect(REPORTED).toContain('localhost/admin:deploy')
		expect(REPORTED).toContain('>exited<')
		expect(REPORTED).toContain('Exited (0) 3 hours ago')
		expect(REPORTED).toContain('rewritten once a minute')
	})

	// v2 measured cells: RSS renders for the measured app, the stopped app
	// renders absence, and CPU is a burned total, never a percentage.
	test('per-app metrics render measured, absent stays absent', () => {
		expect(REPORTED).toContain('59.1 MiB')
		expect(REPORTED).toContain('cpu')
		expect(REPORTED).not.toMatch(/\d+(\.\d+)?%/)
	})

	test('an absent projection says so, and a degraded one carries its reason', () => {
		expect(MISSING).toContain('No apps projection yet')
		const degradedApps = screen(parse(record('ready', '')), {
			kind: 'ok',
			record: { generated: 1753747200, result: 'degraded', reason: 'podman_unavailable', apps: [] },
		})
		expect(degradedApps).toContain('podman_unavailable')
		expect([...degradedApps.matchAll(/>self</g)].length).toBe(1)
	})

	test('the RSS cell carries both the readable figure and the byte-exact one', () => {
		expect(READY).toContain('57.7 MiB')
		expect(READY).toContain('59128 KiB')
	})

	test('the App uptime is the App uptime, and the host uptime is separate', () => {
		expect(READY).toContain('4h 12m')
		expect(READY).toContain('3d 03:51')
	})
})

describe('the loading frame and the operations column', () => {
	// One navigation frame arrives with nothing aboard. It must read as
	// loading — skeletons, aria-busy — never as em dashes, which are the
	// page's word for "the host reported absence".
	test('the empty navigation frame is a skeleton, never a report of absence', () => {
		const html = render(Page({ params: {}, loading: true, data: undefined }))

		expect(html).toContain('data-slot="skeleton"')
		expect(html).toContain('aria-busy="true"')
		expect(html).not.toContain('Not running')
		expect(html).not.toContain('—')
	})

	// The bug this pins was seen live 2026-08-06: hydration passes a frame
	// with loading already false and no payload, and the page rendered the
	// full "No boot record" state — claiming the host reported absence when
	// nothing had been asked yet. An absent payload is a loading frame,
	// whatever `loading` says.
	test('no payload is a skeleton even when loading reads false', () => {
		const html = render(Page({ params: {}, loading: false, data: undefined }))

		expect(html).toContain('data-slot="skeleton"')
		expect(html).not.toContain('No boot record')
		expect(html).not.toContain('—')
	})

	const withOps = (operable: boolean) => render(Page({
		params: {},
		loading: false,
		data: {
			...data(parse(record('ready', '')), parseApps(projection([
				'app\tdemo\tlocalhost/demo:deploy\trunning\t2026-08-02 12:00:00 +0000 UTC\tUp 2 hours\t51200\t9000',
				'app\tledger\tlocalhost/ledger:deploy\texited\t2026-08-02 10:00:00 +0000 UTC\tExited (0) 3 hours ago\t-\t-',
			]))),
			operable,
		},
	}))

	// The capability renders; an absent capability does not render disabled
	// buttons pretending the panel could act if you asked nicer.
	test('the actions column exists exactly when the request FIFO is mounted', () => {
		const off = withOps(false)
		expect(off).not.toContain('<button')
		expect(off).not.toContain('>Actions<')

		const on = withOps(true)
		expect(on).toContain('>Actions<')
		expect(on).toContain('>Restart<')
		expect(on).toContain('>Stop<')
		expect(on).toContain('>Start<')
	})

	// Remove mirrors what the host will actually do: the agent's bare
	// `podman rm` refuses a running container, so only a stopped row offers
	// the button. One running app, one exited app — exactly one Remove.
	test('remove is offered only where the host would accept it', () => {
		const on = withOps(true)
		expect([...on.matchAll(/>Remove</g)].length).toBe(1)
		const rows = on.split('<tr').filter(row => row.includes('>Remove<'))
		expect(rows.length).toBe(1)
		expect(rows[0]).toContain('ledger')
		expect(rows[0]).not.toContain('>demo<')
	})

	// The confirmation strip is operator state, never a default: a fresh
	// render asks nobody to type anything, and the danger button that sends
	// the verb does not exist until Remove is clicked.
	test('no confirmation strip renders unbidden', () => {
		expect(withOps(true)).not.toContain('Type the App name to confirm')
	})

	// The in-flight strip belongs to a request THIS client sent: a result row
	// arriving in the payload alone — someone else's operation — must not
	// render a spinner nobody started here.
	test('a foreign result renders no in-flight strip', () => {
		const html = render(Page({
			params: {},
			loading: false,
			data: {
				...data(parse(record('ready', ''))),
				operable: true,
				ops: {
					kind: 'ok',
					record: { generated: 1754000000, id: 'deadbeef00000000', verb: 'restart', app: 'demo', status: 'ok', detail: '' },
				},
			},
		}))

		expect(html).not.toContain('Operation in flight')
	})
})

describe('the identity check', () => {
	// The only verification an Owner can perform right now, from another window,
	// with no auth. It is the most operationally useful line on the page and it
	// disappears easily in a refactor.
	test('the fingerprint comparison line survives', () => {
		for (const [state, html] of ALL) {
			expect(html, state).toContain('Compare this with what your ssh client printed.')
		}
	})

	test('the fingerprint itself is shown when there is a record', () => {
		expect(READY).toContain('SHA256:0Q6bTLrCkKPGVJDLj4C1MoWMSC0kLmqYX1Amof2fdKs')
	})
})

describe('the canonical URLs', () => {
	// The URL is derived from the registry's claim and the boot record's name —
	// the App on the host port rides the host name itself, everyone else rides
	// `<app>.<host>`. Turns red if a URL ever gets stored per App or composed
	// any other way.
	test('each claimed name shows the URL its claim derives', () => {
		const rows = NAMED.split('<tr')
		const admin = rows.find(row => row.includes('/apps/admin'))
		const blog = rows.find(row => row.includes('/apps/blog'))

		expect(admin).toContain('>https://canary.ajo.dev<')
		expect(blog).toContain('>https://blog.canary.ajo.dev<')
	})

	// Turns red when someone starts composing URLs from the App name alone.
	// No registry means no address: a guessed URL the panel vouches for is
	// worse than none.
	test('no registry means no URL, never one guessed from the name', () => {
		expect(REPORTED).not.toContain('https://')
	})

	// The same public-name rule the ceremony's rpId rides: a flat hostname
	// (QEMU's fixture, a bare test host) is not an address the panel may
	// print, claims or not.
	test('a flat hostname never becomes a URL even with claims aboard', () => {
		expect(named('ajo-server')).not.toContain('https://')
	})

	test('the footer names the registry among its sources', () => {
		for (const [state, html] of ALL) {
			expect(html, state).toContain('/ajo/state/ports/ports.tsv')
		}
	})
})

describe('the alerts card', () => {
	const withAlerts = (view: NonNullable<Data['alerts']>) => render(Page({
		params: {},
		loading: false,
		data: { ...data(parse(record('ready', ''))), alerts: view },
	}))

	// The three legacy states carry no alerts payload — an old server or a
	// test fixture — and must not render a card about a watchdog that is
	// not reporting.
	test('no payload, no card', () => {
		for (const [state, html] of ALL) expect(html, state).not.toContain('>Alerts<')
	})

	test('the channel wears its label, and quiet is a sentence, not a chart', () => {
		const html = withAlerts({ channel: 'resend', ran: 1786200000000, incidents: [] })

		expect(html).toContain('>Alerts<')
		expect(html).toContain('>resend<')
		expect(html).toContain('Nothing observed wrong right now')
	})

	// Turns red when "unconfigured" starts rendering as if mail could leave:
	// the panel must say NO mail leaves, and point the operator at the
	// Configuration screen where the channel is actually set up.
	test('unconfigured says no mail leaves, and links Configuration', () => {
		const html = withAlerts({ channel: 'unconfigured', ran: 1786200000000, incidents: [] })

		expect(html).toContain('No mail leaves this host')
		expect(html).toContain('href="/config"')
		expect(html).toContain('Configuration')
	})

	test('an active incident renders title, detail and since', () => {
		const html = withAlerts({
			channel: 'resend',
			ran: 1786200000000,
			incidents: [{ key: 'app:demo', title: 'App demo is down', detail: 'The host reports demo as "exited".', since: 1786199000000 }],
		})

		expect(html).toContain('App demo is down')
		expect(html).toContain('exited')
		expect(html).not.toContain('Nothing observed wrong')
	})

	// The channel's own health, visible without a heartbeat: a failed send
	// wears its classified code where the operator already looks.
	test('a failed send wears its classified code', () => {
		const html = withAlerts({
			channel: 'resend',
			ran: 1786200000000,
			incidents: [],
			sent: { at: 1786200000000, ok: false, code: 'auth', subject: '[ajo] host: x' },
		})

		expect(html).toContain('last mail failed: auth')
	})

	test('a sent mail reads sent, and no recipient address reaches the render', () => {
		const html = withAlerts({
			channel: 'resend',
			ran: 1786200000000,
			incidents: [],
			sent: { at: 1786200000000, ok: true, subject: '[ajo] host: x' },
		})

		expect(html).toContain('last mail sent')
		// The view carries label and outcomes only — an address showing up
		// would mean the configuration leaked into the payload.
		expect(html).not.toContain('owner@')
		expect(html).not.toContain('alerts@')
	})
})

describe('what is not running', () => {
	test('every absent capability is listed with its condition', () => {
		for (const [state, html] of ALL) {
			expect(html, state).toContain('Not running')
			expect([...html.matchAll(/>absent</g)].length, state).toBe(5)
			expect(html, state).toContain('kit deploy')
		}
	})

	// These capabilities landed; a row still calling them absent would be the
	// page lying in the reassuring direction's mirror image. Auth is the
	// newest: the reader had to sign in to see this page, so a row calling
	// auth absent — or a withheld reason blaming its absence — would be false.
	test('landed capabilities no longer appear as absent', () => {
		for (const [state, html] of ALL) {
			expect(html, state).not.toContain('Container inventory')
			expect(html, state).not.toContain('nginx is installed and in no runlevel')
			expect(html, state).not.toContain('>Auth<')
			expect(html, state).not.toContain('this page has no auth')
		}
	})
})

// The host tab shows one row per App: the flat projection folds by the
// composed-name convention, production speaks for the group, and the other
// environments live behind the App page's Environments tab.
describe('apps group by their composed names', () => {
	const GROUPED = screen(parse(record('ready', '')), parseApps(projection([
		'app\tblog\tlocalhost/blog:v1\trunning\t2026-08-19 08:00:00 +0000 UTC\tUp 1 hour\t51200\t900',
		'app\tstaging.blog\tlocalhost/blog:v2\trunning\t2026-08-19 09:00:00 +0000 UTC\tUp 5 minutes\t40960\t100',
		'app\tdf7c7a.blog\tlocalhost/blog:v3\texited\t2026-08-18 10:00:00 +0000 UTC\tExited (0) 1 day ago\t-\t-',
	])))

	test('three environments render as one App row wearing the count', () => {
		expect([...GROUPED.matchAll(/>blog</g)].length).toBe(1)
		expect(GROUPED).toContain('3 environments')
		expect(GROUPED).not.toContain('staging.blog')
		expect(GROUPED).not.toContain('df7c7a.blog')
	})

	test('production speaks for the group, the others do not leak their cells', () => {
		expect(GROUPED).toContain('Up 1 hour')
		expect(GROUPED).not.toContain('Up 5 minutes')
		expect(GROUPED).toContain('50.0 MiB')
	})

	test('a group without production says so instead of borrowing a state', () => {
		const html = screen(parse(record('ready', '')), parseApps(projection([
			'app\tstaging.shop\tlocalhost/shop:v1\trunning\t2026-08-19 08:00:00 +0000 UTC\tUp 1 hour\t1024\t10',
		])))

		expect(html).toContain('>shop<')
		expect(html).toContain('no production')
		expect(html).not.toContain('staging.shop')
		expect(html).not.toContain('Up 1 hour')
	})
})
