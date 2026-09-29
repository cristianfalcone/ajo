// @vitest-environment happy-dom
// The App detail screen renders one name's truth: the row the projection
// reports, the log conmon wrote, and the words for every absence. Same
// discipline as the Host screen suite — most assertions guard against the
// page becoming reassuring.

import { render as mount } from 'ajo'
import { render } from 'ajo/html'
import { afterEach, describe, expect, test, vi } from 'vitest'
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
	ops: [],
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
		// The route names the App before its payload lands: the frame keeps its one h1.
		expect(html.match(/<h1\b/g)).toHaveLength(1)
		expect(html).toMatch(/<h1[^>]*><span class="break-all">demo<\/span><\/h1>/)
	})

	test('no payload is a skeleton even when loading reads false, never a blank', () => {
		const html = render(Page({ params: { name: 'demo' }, loading: false, data: undefined }))

		expect(html).toContain('data-slot="skeleton"')
	})
})

describe('App settings navigation', () => {
	test('renders only when the server authorized this browser session', () => {
		expect(screen({ manageSettings: true })).toContain('href="/apps/demo/settings/domains"')
		expect(screen({ manageSettings: true })).toContain('href="/apps/demo/settings/secrets"')
		expect(screen({ manageSettings: false })).not.toContain('/apps/demo/settings/')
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

	// The claim makes the URL derivable at once, but the name serves only
	// when the certs projection says so. Until then: words, not a door.
	test('a name the host has not issued for shows its URL without a link', () => {
		const html = screen({
			ports: registry(['port\tdemo\t8081']),
			site: 'canary.ajo.dev',
			certs: { kind: 'ok', record: { generated: 1754500000, result: 'ready', reason: '', rows: [] } },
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
					rows: [{ name: 'demo.canary.ajo.dev', status: 'ok', detail: 'current' }],
				},
			},
		})

		expect(html).toContain('href="https://demo.canary.ajo.dev"')
		expect(html).not.toContain('Setting up HTTPS')
	})

	test('keeps the existing address after a failed renewal, but not before first issuance', () => {
		for (const detail of ['acme_status_1', 'no_material']) {
			const html = screen({ ports: registry(['port\tdemo\t8081']), site: 'canary.ajo.dev',
				certs: { kind: 'ok', record: { generated: 1754500000, result: 'ready', reason: '', rows: [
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

	test('a foreign ops receipt renders no in-flight strip', () => {
		const html = screen({
			ops: [{ id: 'd'.repeat(32), kind: 'ops', target: 'demo', state: 'succeeded', detail: '', generated: 1754000000, operation: 'restart' }],
			operable: true,
		})

		expect(html).not.toContain('Operation in flight')
	})

	// The words on screen, not the class names (the tabs style themselves with calc(100%-1px)).
	test('no percentage and no verdict anywhere', () => {
		for (const html of [screen(), screen({ apps: apps([]) })]) {
			const text = html.replace(/<[^>]*>/g, ' ')
			expect(text).not.toMatch(/\d+(\.\d+)?%/)
			expect(text).not.toContain('healthy')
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
		expect(html).toContain('An environment of')
		expect(html).toContain('"/apps/demo"')
		// The title breaks anywhere, so a long App name never widens the page.
		expect(html).toMatch(/<h1[^>]*><span class="break-all">staging\.demo<\/span><\/h1>/)
	})
})

// The client side of the screen: Playa tabs, the typed removal strip and the
// operation correlated by request id.
describe('the interactive screen', () => {
	const STOPPED = 'app\tstaging.demo\tlocalhost/demo:v2\texited\t2026-08-19 09:00:00 +0000 UTC\tExited (0)\t-\t100'
	const draw = (over: Partial<Detail> = {}) => mount(Page({ params: { name: 'demo' }, loading: false, data: data(over) }), document.body)
	const button = (label: string) => {
		const found = [...document.querySelectorAll('button')].find(item => item.textContent?.trim() === label)
		if (!found) throw new Error(`Missing button: ${label}`)
		return found
	}
	const sent = () => vi.mocked(fetch).mock.calls.map(([url, init]) => [url, JSON.parse(String(init?.body))])

	afterEach(() => {
		mount(null, document.body)
		vi.unstubAllGlobals()
	})

	test('the sections are tabs: a click or focus shows exactly one labelled panel', () => {
		draw()
		const tabs = [...document.querySelectorAll<HTMLButtonElement>('[role="tablist"] [role="tab"]')]
		expect(tabs.map(tab => tab.textContent)).toEqual(['Overview', 'Versions', 'Logs', 'Environments', 'Data'])
		expect(document.body.textContent).not.toContain('listening on 8080')

		button('Logs').click()
		expect(button('Logs').getAttribute('aria-selected')).toBe('true')
		expect(document.body.textContent).toContain('listening on 8080')
		expect(document.querySelectorAll('[role="tabpanel"]')).toHaveLength(1)

		// Arrow keys move focus between tabs, and focus selects (automatic activation).
		button('Data').focus()
		expect(button('Data').getAttribute('aria-selected')).toBe('true')
		expect(document.querySelector('[role="tabpanel"]')!.getAttribute('aria-labelledby')).toBe(button('Data').id)
		expect(document.body.textContent).toContain('everything')
		expect(document.body.textContent).not.toContain('listening on 8080')
	})

	test('Deploy shows the command to copy and both ways a version arrives', async () => {
		const writeText = vi.fn(async () => undefined)
		vi.stubGlobal('navigator', { ...navigator, clipboard: { writeText } })
		draw()
		button('Deploy').click()
		const dialog = document.querySelector('dialog')!
		expect(dialog.textContent).toContain('pnpm kit deploy')
		expect(dialog.textContent).toMatch(/over\s+SSH with a key, or over HTTPS with an App token/)
		button('Copy').click()
		await vi.waitFor(() => expect(button('Copied')).toBeTruthy())
		expect(writeText).toHaveBeenCalledWith('pnpm kit deploy')
	})

	test('an operation stays in flight until its own result arrives, then can be dismissed', async () => {
		vi.stubGlobal('fetch', vi.fn(async () => new Response(JSON.stringify({ id: 'mine' }), { headers: { 'Content-Type': 'application/json' } })))
		draw({ operable: true })
		button('Restart').click()
		await vi.waitFor(() => expect(document.body.textContent).toContain('Operation in flight'))
		expect(sent()).toEqual([['?/operate', { verb: 'restart', app: 'demo' }]])
		expect(button('Stop').disabled).toBe(true)

		const receipt = (id: string): Detail['ops'][number] => ({ id, kind: 'ops', target: 'demo', state: 'succeeded', detail: '', generated: 1, operation: 'restart' })
		draw({ operable: true, ops: [receipt('another')] })
		expect(document.body.textContent).toContain('Operation in flight')
		// A later receipt beside it does not hide the one this screen waits for.
		draw({ operable: true, ops: [receipt('later'), receipt('mine')] })
		expect(document.body.textContent).toContain('Restarted demo')
		expect(button('Stop').disabled).toBe(false)
		button('Dismiss').click()
		expect(document.body.textContent).not.toContain('Restarted demo')
	})

	test('removing an environment waits for its exact typed name', async () => {
		vi.stubGlobal('fetch', vi.fn(async () => new Response(JSON.stringify({ id: 'removal' }), { headers: { 'Content-Type': 'application/json' } })))
		draw({ operable: true, apps: apps([DEMO, STOPPED]) })
		button('Environments').click()
		button('Remove').click()
		expect(button('Confirm removal').disabled).toBe(true)
		const input = document.querySelector<HTMLInputElement>('[aria-label="Type the environment name to confirm removal"]')!
		input.value = 'staging.demo'
		input.dispatchEvent(new Event('input', { bubbles: true }))
		button('Confirm removal').click()
		await vi.waitFor(() => expect(document.querySelector('[aria-label="Type the environment name to confirm removal"]')).toBeNull())
		expect(sent()).toEqual([['?/operate', { verb: 'remove', app: 'staging.demo', confirm: 'staging.demo' }]])
	})
})

// The versions the host keeps and activation. The host activates a version of
// an App running or stopped, and a version older than the newest asks first:
// the App's data and migrations stay as the newest version left them.
describe('versions and activation', () => {
	const RUNNING = 'app\tdemo\tlocalhost/demo:v30\trunning\t2026-08-02 12:00:00 +0000 UTC\tUp 2 hours\t51200\t9000'
	const EXITED = 'app\tdemo\tlocalhost/demo:v20\texited\t2026-08-02 12:00:00 +0000 UTC\tExited (0)\t-\t9000'
	const images = parseImagesState([
		'schema\tajo.images.state/v1',
		'generated\t1785757788',
		'result\tready',
		'reason\t',
		...[10, 20, 30].map(epoch => `image\tlocalhost/demo\tv${epoch}\tsha256:${String(epoch).repeat(6)}\t2026-08-${epoch / 10} 09:00:00 +0000 UTC\t${epoch} MB`),
		'',
	].join('\n'))
	const draw = (row: string) => mount(Page({ params: { name: 'demo' }, loading: false, data: data({ operable: true, apps: apps([row]), images }) }), document.body)
	const find = (label: string) => [...document.querySelectorAll('button')].find(item => item.textContent?.trim() === label)
	const sent = () => vi.mocked(fetch).mock.calls.map(([, init]) => JSON.parse(String(init?.body)))

	afterEach(() => {
		mount(null, document.body)
		vi.unstubAllGlobals()
	})

	test('newest first, the running one marked, and activation while the App runs', async () => {
		vi.stubGlobal('fetch', vi.fn(async () => new Response(JSON.stringify({ id: 'activation' }), { headers: { 'Content-Type': 'application/json' } })))
		draw(RUNNING)
		find('Versions')!.click()
		const rows = [...document.querySelectorAll('tbody tr')].map(row => row.querySelector('bdi')?.textContent)
		expect(rows).toEqual(['v30', 'v20', 'v10'])
		expect(document.querySelector('tbody tr')!.textContent).toContain('Newest')
		// The version it runs has nothing to activate; the older ones ask first,
		// with no Stop before them.
		expect(find('Activate v30')).toBeUndefined()
		const older = [...document.querySelectorAll<HTMLButtonElement>('[data-slot="alert-dialog-trigger"]')]
		expect(older.map(trigger => trigger.textContent)).toEqual(['Activate v20', 'Activate v10'])
		older[0]!.click()
		await vi.waitFor(() => expect(document.querySelector('[role="alertdialog"]')!.hasAttribute('open')).toBe(true))
		expect(document.querySelector('[role="alertdialog"]')!.textContent).toContain('the host starts v30 again')
		document.querySelector<HTMLButtonElement>('[role="alertdialog"] [data-slot="alert-dialog-action"]')!.click()
		await vi.waitFor(() => expect(sent()).toEqual([{ verb: 'activate', app: 'demo', arg: 'v20' }]))
	})

	test('a stopped App activates the newest at once and an older one after its confirmation', async () => {
		vi.stubGlobal('fetch', vi.fn(async () => new Response(JSON.stringify({ id: 'activation' }), { headers: { 'Content-Type': 'application/json' } })))
		draw(EXITED)
		find('Versions')!.click()
		expect(find('Activate v20')).toBeUndefined()

		// The older one opens its confirmation and sends nothing yet.
		const older = [...document.querySelectorAll<HTMLButtonElement>('[data-slot="alert-dialog-trigger"]')]
		expect(older.map(trigger => trigger.textContent)).toEqual(['Activate v10'])
		older[0]!.click()
		await vi.waitFor(() => expect(document.querySelector('[role="alertdialog"]')!.hasAttribute('open')).toBe(true))
		expect(document.querySelector('[role="alertdialog"]')!.textContent).toContain('the newest version left them')
		expect(vi.mocked(fetch)).not.toHaveBeenCalled()
		document.querySelector<HTMLButtonElement>('[data-slot="alert-dialog-action"]')!.click()
		await vi.waitFor(() => expect(sent()).toEqual([{ verb: 'activate', app: 'demo', arg: 'v10' }]))

		// The newest one is the way forward and needs no confirmation.
		mount(null, document.body)
		vi.mocked(fetch).mockClear()
		draw(EXITED)
		find('Versions')!.click()
		const newest = [...document.querySelectorAll('button')].find(item => item.textContent === 'Activate v30' && item.dataset.slot !== 'alert-dialog-trigger')!
		newest.click()
		await vi.waitFor(() => expect(sent()).toEqual([{ verb: 'activate', app: 'demo', arg: 'v30' }]))
	})

	test('the result names the version activated', async () => {
		vi.stubGlobal('fetch', vi.fn(async () => new Response(JSON.stringify({ id: 'mine' }), { headers: { 'Content-Type': 'application/json' } })))
		draw(EXITED)
		find('Versions')!.click()
		;[...document.querySelectorAll('button')].find(item => item.textContent === 'Activate v30')!.click()
		await vi.waitFor(() => expect(document.body.textContent).toContain('Operation in flight'))
		mount(Page({ params: { name: 'demo' }, loading: false, data: data({ operable: true, apps: apps([RUNNING]), images, ops: [
			{ id: 'mine', kind: 'ops', target: 'demo', state: 'succeeded', detail: 'v30', generated: 1, operation: 'activate' },
		] }) }), document.body)
		expect(document.body.textContent).toContain('Activated v30')
		expect(document.body.textContent).toContain('demo runs v30.')
	})
})

// The log viewer: following shows new lines as the host writes them; pausing
// holds the view; search narrows the lines in view.
describe('the log viewer', () => {
	const later = parseLogWindow(logText + '2026-08-03T10:31:17.000000000+00:00 stdout F a later line\n', 8192, true)
	const draw = (log = data().log) => mount(Page({ params: { name: 'demo' }, loading: false, data: data({ log }) }), document.body)
	const logs = () => document.querySelector('[role="log"]')!

	afterEach(() => mount(null, document.body))

	test('follows new lines until paused, and search narrows the view', () => {
		draw()
		;[...document.querySelectorAll('button')].find(item => item.textContent === 'Logs')!.click()
		expect(logs().getAttribute('aria-label')).toBe('Log of demo')
		expect(logs().textContent).toContain('listening on 8080')
		draw(later)
		expect(logs().textContent).toContain('a later line')

		const follow = document.querySelector<HTMLInputElement>('[role="switch"]')!
		expect(follow.checked).toBe(true)
		follow.click()
		expect(logs().getAttribute('aria-live')).toBe('off')
		draw(parseLogWindow(logText + '2026-08-03T10:31:18.000000000+00:00 stdout F while paused\n', 8192, true))
		expect(logs().textContent).not.toContain('while paused')
		follow.click()
		expect(logs().textContent).toContain('while paused')

		const search = document.querySelector<HTMLInputElement>('input[type="search"]')!
		search.value = 'FAILED'
		search.dispatchEvent(new Event('input', { bubbles: true }))
		expect(logs().textContent).toContain('something failed')
		expect(logs().textContent).not.toContain('listening on 8080')
		expect(document.body.textContent).toContain('1 of 3 lines in view match.')
	})
})
