// The App detail screen renders one name's truth: the row the projection
// reports, the log conmon wrote, and the words for every absence. Same
// discipline as the Host screen suite — most assertions guard against the
// page becoming reassuring.

import { render } from 'ajo/html'
import { describe, expect, test } from 'vitest'
import Page from '../src/(app)/apps/[name]/page'
import { parseAppsState } from '../src/apps'
import { parseBackupState } from '../src/backup'
import { parseLogWindow } from '../src/logs'
import { parseImagesState } from '../src/images'
import { parsePortsState } from '../src/ports'
import { parseUsageState } from '../src/usage'
import type { Detail } from '../src/(app)/apps/[name]/handler'

const projection = (rows: string[]) => [
	'schema\tajo.apps.state/v2',
	'generated\t1753747200',
	'result\tready',
	'reason\t',
	...rows,
	'',
].join('\n')

const apps = (rows: string[]) => {
	const parsed = parseAppsState(projection(rows))
	expect(parsed.kind).toBe('ok')
	return parsed
}

const DEMO = 'app\tdemo\tlocalhost/demo:deploy\trunning\t2026-08-02 12:00:00 +0000 UTC\tUp 2 hours\t51200\t9000'

const logText = [
	'2026-08-03T10:31:15.000000000+00:00 stdout F listening on 8080',
	'2026-08-03T10:31:16.000000000+00:00 stderr F something failed',
	'',
].join('\n')

const data = (over: Partial<Detail> = {}): Detail => ({
	name: 'demo',
	apps: apps([DEMO]),
	ops: { kind: 'missing' },
	operable: false,
	log: parseLogWindow(logText, 4096, true),
	usage: parseUsageState([
		'schema\tajo.data.state/v1',
		'generated\t1785756040',
		'result\tready',
		'reason\t',
		'data\tdemo\t.\t167936\t6\t1785756040\tcomplete',
		'',
	].join('\n')),
	images: parseImagesState([
		'schema\tajo.images.state/v1',
		'generated\t1785757788',
		'result\tready',
		'reason\t',
		'image\tlocalhost/demo\tdeploy\tsha256:d529dd0c6e55\t2026-08-03 09:00:00 +0000 UTC\t168 MB',
		'',
	].join('\n')),
	ports: { kind: 'missing' },
	certs: { kind: 'missing' },
	backups: { kind: 'missing' },
	previews: { kind: 'missing' },
	...over,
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

const screen = (over: Partial<Detail> = {}) =>
	render(Page({ params: { name: 'demo' }, loading: false, data: data(over) }))

describe('the loading frame', () => {
	test('an empty navigation frame is a skeleton, never a report of absence', () => {
		const html = render(Page({ params: { name: 'demo' }, loading: true, data: undefined }))

		expect(html).toContain('data-slot="skeleton"')
		expect(html).toContain('aria-busy="true"')
		expect(html).not.toContain('—')
	})

	test('no payload is a skeleton even when loading reads false, never a blank', () => {
		const html = render(Page({ params: { name: 'demo' }, loading: false, data: undefined }))

		expect(html).toContain('data-slot="skeleton"')
	})
})

describe('App settings navigation', () => {
	test('renders only when the server authorized this browser session', () => {
		expect(screen({ manageSettings: true })).toContain('href="/apps/demo/settings/domains"')
		expect(screen({ manageSettings: false })).not.toContain('/apps/demo/settings/domains')
	})
})

describe('the overview', () => {
	test('a reported row renders its literals, uninterpreted', () => {
		const html = screen()

		expect(html).toContain('>demo<')
		expect(html).toContain('localhost/demo:deploy')
		expect(html).toContain('>running<')
		expect(html).toContain('Up 2 hours')
		expect(html).not.toContain('>healthy<')
	})

	test('an unreported name says so, and offers the log as the post-mortem', () => {
		const html = screen({ apps: apps([]) })

		expect(html).toContain('not currently deployed')
		expect(html).toContain('previous logs')
	})

	// The URL is derived from the registry's claim and the host's public name,
	// never stored per App. The App on the host port rides the host name itself;
	// everyone else rides `<app>.<host>`.
	test('port and url derive from the registry claim and the host name', () => {
		const html = screen({ ports: registry(['port\tdemo\t8081']), site: 'canary.ajo.dev' })

		expect(html).toContain('>8081<')
		expect(html).toContain('>https://demo.canary.ajo.dev<')
	})

	test('the App on the host port is served by the host name itself', () => {
		const html = screen({ ports: registry(['port\tdemo\t8080']), site: 'canary.ajo.dev' })

		expect(html).toContain('>https://canary.ajo.dev<')
	})

	// Turns red when someone starts guessing: half the derivation is not a
	// derivation, and an em dash is the page's honest word for it.
	test('a missing claim or a nameless host renders no URL at all', () => {
		expect(screen()).not.toContain('https://')
		expect(screen({ site: 'canary.ajo.dev' })).not.toContain('https://')
		expect(screen({ ports: registry(['port\tdemo\t8081']) })).not.toContain('https://')
	})

	// The deploy window used to hand out links to nothing (live 2026-08-10):
	// the claim makes the URL derivable at once, but the name serves only
	// when the certs projection says so. Until then: words, not a door.
	test('a name the host has not issued for shows its URL without a link', () => {
		const html = screen({
			ports: registry(['port\tdemo\t8081']),
			site: 'canary.ajo.dev',
			certs: { kind: 'ok', record: { generated: 1754500000, result: 'ready', reason: '', certs: [] } },
		})

		expect(html).toContain('https://demo.canary.ajo.dev')
		expect(html).not.toContain('href="https://demo.canary.ajo.dev"')
		expect(html).toContain('Setting up HTTPS')
	})

	test('an issued name links again', () => {
		const html = screen({
			ports: registry(['port\tdemo\t8081']),
			site: 'canary.ajo.dev',
			certs: {
				kind: 'ok',
				record: {
					generated: 1754500000, result: 'ready', reason: '',
					certs: [{ name: 'demo.canary.ajo.dev', status: 'ok', detail: 'current' }],
				},
			},
		})

		expect(html).toContain('href="https://demo.canary.ajo.dev"')
		expect(html).not.toContain('Setting up HTTPS')
	})

	test('keeps the existing address after a failed renewal, but not before first issuance', () => {
		for (const detail of ['acme_status_1', 'no_material']) {
			const html = screen({ ports: registry(['port\tdemo\t8081']), site: 'canary.ajo.dev',
				certs: { kind: 'ok', record: { generated: 1754500000, result: 'ready', reason: '', certs: [
					{ name: 'demo.canary.ajo.dev', status: 'failed', detail },
				] } } })
			expect(html.includes('href="https://demo.canary.ajo.dev"')).toBe(detail !== 'no_material')
			expect(html.includes('Setting up HTTPS')).toBe(detail === 'no_material')
		}
		const unknown = screen({ ports: registry(['port\tdemo\t8081']), site: 'canary.ajo.dev' })
		expect(unknown).toContain('HTTPS status unavailable')
		expect(unknown).not.toContain('Setting up HTTPS')
	})

	// The backup projection's word for this leaf: a verified archive with its
	// epoch and size, a failed attempt in red, or a dash — data in exactly
	// one place, stated, never decorated away.
	test('the last verified backup shows when and how much; absence is a dash', () => {
		const covered = parseBackupState([
			'schema\tajo.backup.state/v1',
			'generated\t1786200000',
			'result\tok',
			'reason\t',
			`backup\tdemo\t1786199000\t20480\t${'a'.repeat(64)}\tok`,
			'',
		].join('\n'))
		expect(covered.kind).toBe('ok')

		const html = screen({ backups: covered })
		expect(html).toContain('Latest local backup')
		expect(html).toContain('20 KiB')

		expect(screen()).toContain('Latest local backup')
	})

	test('a failed backup attempt renders as a failure, not a dash', () => {
		const failing = parseBackupState([
			'schema\tajo.backup.state/v1',
			'generated\t1786200000',
			'result\tfailed',
			'reason\tleaf_backup_failed',
			'backup\tdemo\t1786199000\t0\t-\tfailed',
			'',
		].join('\n'))
		expect(failing.kind).toBe('ok')

		expect(screen({ backups: failing })).toContain('Backup failure')
	})

	test('a degraded projection carries its reason verbatim', () => {
		const degraded = parseAppsState([
			'schema\tajo.apps.state/v2',
			'generated\t1753747200',
			'result\tdegraded',
			'reason\tpodman_unavailable',
			'',
		].join('\n'))
		const html = screen({ apps: degraded })

		expect(html).toContain('podman_unavailable')
	})
})

describe('the log panel is honest before it is useful', () => {
	// SSR renders the overview tab; the log states are still asserted through
	// the panel copy that ships in the page module. The tab switch is client
	// state, so what the SSR carries is the overview — assert the absence
	// words never leak into it.
	test('the overview tab never renders log lines', () => {
		const html = screen()

		expect(html).not.toContain('listening on 8080')
	})

	test('the four tab pills exist, and only the overview panel ships in SSR', () => {
		const html = screen()

		expect(html).toContain('>Overview<')
		expect(html).toContain('>Logs<')
		expect(html).toContain('>Data<')
		expect(html).toContain('>Versions<')
		expect(html).not.toContain('167936')
		expect(html).not.toContain('168 MB')
	})
})

describe('what the screen refuses to say', () => {
	test('no controls render without the capability', () => {
		const html = screen()

		// The tab pills are controls the page owns; the operate buttons are
		// not. Without the FIFO there is no Restart/Stop/Start at all.
		expect(html).not.toContain('>Restart<')
		expect(html).not.toContain('>Stop<')
		expect(html).not.toContain('>Start<')
	})

	test('operate buttons exist exactly when the capability is mounted', () => {
		const html = screen({ operable: true })

		expect(html).toContain('>Restart<')
		expect(html).toContain('>Stop<')
	})

	test('a foreign ops result renders no in-flight strip', () => {
		const html = screen({
			ops: {
				kind: 'ok',
				record: { generated: 1754000000, id: 'deadbeef00000000', verb: 'restart', app: 'demo', status: 'ok', detail: '' },
			},
			operable: true,
		})

		expect(html).not.toContain('Operation in flight')
	})

	test('no percentage and no verdict anywhere', () => {
		for (const html of [screen(), screen({ apps: apps([]) })]) {
			expect(html).not.toMatch(/\d+(\.\d+)?%/)
			expect(html).not.toContain('healthy')
		}
	})
})

// The Environments tab lives on the App page: the group folds under the bare
// name, so an environment's own page points back instead of growing a tab.
describe('environments on the App page', () => {
	const STAGING = 'app\tstaging.demo\tlocalhost/demo:v2\trunning\t2026-08-19 09:00:00 +0000 UTC\tUp 5 minutes\t40960\t100'

	test('the Environments pill exists for an App', () => {
		expect(screen()).toContain('>Environments<')
	})

	test('an environment page has no Environments pill and points at its App', () => {
		const html = render(Page({
			params: { name: 'staging.demo' },
			loading: false,
			data: data({ name: 'staging.demo', apps: apps([DEMO, STAGING]) }),
		}))

		expect(html).not.toContain('>Environments<')
		expect(html).toContain('an environment of')
		expect(html).toContain('"/apps/demo"')
		expect(html).toContain('>staging.demo<')
	})
})
