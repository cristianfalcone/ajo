// The admin task walkthrough: the seven tasks an operator comes to the admin
// for, driven through the real screens with Playwright against `kit dev` on a
// fixture host, in light, dark and 390 px. Each task records its clicks,
// fields and keystrokes, time, pages and whether documentation was needed,
// and every page it visits gets the screens plays and a capture.
//
// Usage (see README.md): node tests/walkthrough/run.ts [--out <new directory>]

import { execFileSync, spawn } from 'node:child_process'
import { randomBytes } from 'node:crypto'
import { existsSync, mkdirSync, readFileSync, readdirSync, rmSync, statSync, writeFileSync } from 'node:fs'
import { createServer } from 'node:net'
import { join, relative, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import { chromium, type Browser, type BrowserContext, type Locator, type Page } from 'playwright'
import { HOSTNAME, world } from './host.ts'
import { install, type Plays } from './plays.ts'

const app = fileURLToPath(new URL('../../', import.meta.url))
const kit = join(app, 'node_modules/ajo-kit/dist/bin/kit.js')
const at = process.argv.indexOf('--out')
const out = resolve(at > 0 ? process.argv[at + 1] : join(app, '.tmp/walkthrough', new Date().toISOString().replace(/[:.]/g, '-')))
if (existsSync(out)) throw new Error(`The output directory already exists: ${out}`)
mkdirSync(out, { recursive: true })

// Every credential the run sees. None may reach a capture, a log or the report.
const secrets = new Set<string>()
const redact = (text: string) => [...secrets].reduce((result, secret) => result.split(secret).join('[redacted]'), text)

const log = (line: string) => console.log(`[walkthrough] ${redact(line)}`)

const free = () => new Promise<number>((done, fail) => {
	const server = createServer().listen(0, '127.0.0.1', () => {
		const address = server.address()
		server.close(() => typeof address === 'object' && address ? done(address.port) : fail(new Error('No free port')))
	})
})

const root = join(out, 'world')
const host = world(root)
const port = await free()
const origin = `http://localhost:${port}`
// A throwaway APP_SECRET for this run's sessions and signatures.
const signing = randomBytes(32).toString('hex')
secrets.add(signing)
Object.assign(process.env, {
	AJO_ROOT: root,
	AJO_DATA: join(root, 'data'),
	DATABASE_PATH: join(root, 'data/admin.sqlite'),
	APP_URL: origin,
	APP_SECRET: signing,
	AJO_RP_ID: 'localhost',
	AJO_ORIGINS: origin,
	CI: '1',
	NO_COLOR: '1',
})

const serverLog: string[] = []
let server: ReturnType<typeof spawn> | undefined
let browser: Browser | undefined

const stop = async () => {
	await browser?.close().catch(() => undefined)
	if (server && server.exitCode === null) {
		const exited = new Promise(done => server!.once('exit', done))
		server.kill('SIGTERM')
		await Promise.race([exited, new Promise(done => setTimeout(done, 5000))])
		if (server.exitCode === null) server.kill('SIGKILL')
	}
	host.stop()
	writeFileSync(join(out, 'server.log'), redact(serverLog.join('')))
	// The fixture tree holds the admin database and the host's receipts: nothing to review, so it goes.
	rmSync(root, { recursive: true, force: true })
}

/** The Owner's way in: the admin's own bootstrap hook, which the engine runs at boot and `kit dev` does not. */
const bootstrap = async () => {
	execFileSync(process.execPath, [kit, 'migrate', 'up', '-d', process.env.DATABASE_PATH!], { cwd: app, stdio: ['ignore', 'ignore', 'inherit'] })
	const vite = await import('vite')
	const loader = await vite.createServer({ root: app, logLevel: 'error', server: { middlewareMode: true, hmr: false }, appType: 'custom' })
	try {
		const { db, close } = await loader.ssrLoadModule('ajo-kit/database') as typeof import('ajo-kit/database')
		const wares = await loader.ssrLoadModule('/src/wares.ts') as typeof import('../../src/wares.ts')
		const printed: string[] = []
		const print = console.log
		console.log = (...parts: unknown[]) => { printed.push(parts.join(' ')) }
		try { await wares.bootstrap!({ db: db() } as never) }
		finally { console.log = print }
		await close()
		const claim = printed.join('\n').match(/^ajo_admin_bootstrap_invite\t(\/claim\/\S+)$/m)?.[1]
		if (!claim) throw new Error('The bootstrap hook logged no claim path')
		secrets.add(claim.slice('/claim/'.length))
		return claim
	} finally {
		await loader.close()
	}
}

const serve = () => new Promise<void>((done, fail) => {
	server = spawn(process.execPath, [kit, 'dev', '-p', String(port)], { cwd: app, env: process.env, stdio: ['ignore', 'pipe', 'pipe'] })
	const timer = setTimeout(() => fail(new Error('kit dev did not start within 60 s')), 60_000)
	const read = (chunk: Buffer) => {
		serverLog.push(chunk.toString())
		const served = serverLog.join('').match(/Serving (http:\/\/localhost:\d+)/)?.[1]
		if (!served) return
		clearTimeout(timer)
		// kit dev moves to the next free port; APP_URL and the relying party name this one.
		served === origin ? done() : fail(new Error(`kit dev serves ${served}, not ${origin}`))
	}
	server.stdout!.on('data', read)
	server.stderr!.on('data', read)
	server.once('exit', code => fail(new Error(`kit dev exited with ${code}`)))
})

type Variant = { name: 'light' | 'dark' | 'mobile'; width: number; height: number; scheme: 'light' | 'dark' }
const VARIANTS: Variant[] = [
	{ name: 'light', width: 1280, height: 800, scheme: 'light' },
	{ name: 'dark', width: 1280, height: 800, scheme: 'dark' },
	{ name: 'mobile', width: 390, height: 844, scheme: 'light' },
]

type Violation = { id: string; impact: string | null; help: string; nodes: number; targets: string[] }
type Audit = {
	variant: string
	label: string
	path: string
	capture: string
	focus: { stops: number; checked: number; failures: string[] }
	target: string[]
	reflow: string[]
	motion: string[]
	forced: string[]
	axe: Violation[]
}

const audits: Audit[] = []
const axe = readFileSync(join(app, 'node_modules/axe-core/axe.min.js'), 'utf8')
/** The page's window, with the plays `install` defines. */
type Tab = Window & { __plays: Plays }
/** Waits for the route's data: no loading frame, and the live stream a moment to land. */
const settle = async (page: Page) => {
	await page.waitForFunction(() => !document.querySelector('[aria-busy="true"]'), undefined, { timeout: 15_000 })
	await page.waitForTimeout(300)
}

/** Marks the elements that show a credential, for the capture to mask. */
const secretBoxes = async (page: Page) => {
	await page.evaluate(values => {
		for (const marked of document.querySelectorAll('[data-walkthrough-secret]')) marked.removeAttribute('data-walkthrough-secret')
		const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT)
		for (let node = walker.nextNode(); node; node = walker.nextNode()) {
			if (values.some(value => node!.textContent?.includes(value))) node.parentElement?.setAttribute('data-walkthrough-secret', '')
		}
	}, [...secrets])
	return page.locator('[data-walkthrough-secret]')
}

let captures = 0

const audit = async (page: Page, variant: Variant, label: string) => {
	await settle(page)
	const path = new URL(page.url()).pathname.replace(/^\/claim\/.+$/, '/claim/[token]')
	const capture = join('captures', variant.name, `${String(++captures).padStart(3, '0')}-${label}.png`)
	mkdirSync(join(out, 'captures', variant.name), { recursive: true })
	await page.screenshot({ path: join(out, capture), fullPage: true, mask: [await secretBoxes(page)], maskColor: '#808080' })

	await page.addScriptTag({ content: axe })
	const axeResult = await page.evaluate(async () => {
		const run = (window as unknown as { axe: { run: (context: Document, options: object) => Promise<{ violations: { id: string; impact: string | null; help: string; nodes: { target: unknown[] }[] }[] }> } }).axe.run
		const { violations } = await run(document, { resultTypes: ['violations'] })
		return violations.map(({ id, impact, help, nodes }) => ({ id, impact, help, nodes: nodes.length, targets: nodes.slice(0, 5).map(node => String(node.target)) }))
	})
	const target = await page.evaluate(() => (window as unknown as Tab).__plays.target())

	const stops = await page.evaluate(() => (window as unknown as Tab).__plays.rest())
	const failures: string[] = []
	let checked = 0
	for (let index = 0; index < Math.min(stops + 2, 120); index++) {
		await page.keyboard.press('Tab')
		const found = await page.evaluate(() => (window as unknown as Tab).__plays.focus())
		if (!found) continue
		checked++
		if (found.problem) failures.push(`${found.name} ${found.problem}`)
	}
	await page.evaluate(() => (document.activeElement as HTMLElement | null)?.blur())

	await page.emulateMedia({ forcedColors: 'active' })
	const forced = await page.evaluate(() => (window as unknown as Tab).__plays.forced())
	await page.emulateMedia({ forcedColors: 'none', reducedMotion: 'reduce' })
	const motion = await page.evaluate(() => (window as unknown as Tab).__plays.motion(600))
	await page.emulateMedia({ reducedMotion: 'no-preference' })

	await page.setViewportSize({ width: 320, height: variant.height })
	await page.waitForTimeout(200)
	const reflow = await page.evaluate(() => (window as unknown as Tab).__plays.reflow())
	await page.setViewportSize({ width: variant.width, height: variant.height })

	const entry: Audit = { variant: variant.name, label, path, capture, focus: { stops, checked, failures }, target, reflow, motion, forced, axe: axeResult }
	audits.push(JSON.parse(redact(JSON.stringify(entry))) as Audit)
}

// partly: one half of the task is not in the admin; failed: the run could not finish it.
type Outcome = 'done' | 'partly' | 'failed'
type Result = {
	id: number
	title: string
	variant: string
	outcome: Outcome
	clicks: number
	fields: number
	keys: number
	seconds: number
	pages: string[]
	docs: 'no' | 'yes'
	notes: string[]
}

/** One task's recorder: every action a person would make goes through it. */
class Run {
	clicks = 0
	fields = 0
	keys = 0
	pages: string[] = []
	notes: string[] = []
	docs: 'no' | 'yes' = 'no'
	outcome: Outcome = 'done'
	/** Milliseconds spent in the plays, which the task's time leaves out. */
	audited = 0
	page: Page
	variant: Variant
	/** The paths this variant already played. */
	checked: Set<string>

	constructor(page: Page, variant: Variant, checked: Set<string>) {
		this.page = page
		this.variant = variant
		this.checked = checked
	}

	/** Records the route after a navigation and plays it once per variant. */
	async visit() {
		await settle(this.page)
		const path = new URL(this.page.url()).pathname
		if (this.pages.at(-1) !== path) this.pages.push(path)
		if (this.checked.has(path)) return
		this.checked.add(path)
		const began = performance.now()
		await audit(this.page, this.variant, path === '/' ? 'overview' : path.slice(1).replace(/\//g, '-'))
		this.audited += performance.now() - began
	}

	async click(target: Locator) {
		await target.click()
		this.clicks++
		await this.visit()
	}

	async fill(target: Locator, text: string) {
		await target.click()
		await target.pressSequentially(text)
		this.clicks++
		this.fields++
		this.keys += text.length
	}
}

type Task = { id: number; title: string; run: (run: Run, round: number) => Promise<void> }

/** Waits for text a person would read as the answer, then settles. */
const see = async (page: Page, text: string | RegExp, timeout = 15_000) => {
	await page.getByText(text).first().waitFor({ state: 'visible', timeout })
	await settle(page)
}

const TASKS: Task[] = [
	{
		id: 1, title: 'See if everything is healthy', run: async run => {
			const { page } = run
			await see(page, 'Live')
			// Health is read from what is absent: no Alerts card, and each App's state chip.
			if (await page.getByRole('heading', { name: 'Alerts' }).count()) run.notes.push('the Alerts card is open')
			const exited = await page.getByText('exited', { exact: true }).count()
			run.notes.push(`${exited} App shows exited; no sentence says the host is healthy, it is inferred from the absence of an Alerts card and the App state chips`)
			await run.click(page.getByText('Server details'))
			await see(page, 'CPU busy')
			run.notes.push('host metrics sit in the collapsed Server details')
		},
	},
	{
		id: 2, title: 'Deploy or activate a version', run: async run => {
			const { page } = run
			run.notes.push('deploying a new version is not possible in the admin: it is `kit deploy` from a checkout, which the Versions tab names; activation is measured')
			run.outcome = 'partly'
			run.docs = 'yes'
			await run.click(page.getByRole('link', { name: 'notes', exact: true }))
			await run.click(page.getByRole('tab', { name: 'Versions' }))
			if (!await page.getByRole('button', { name: 'Activate' }).count()) {
				run.notes.push('no Activate button while the App runs; the paragraph under the table says to stop it first')
				await run.click(page.getByRole('button', { name: 'Stop' }))
				await see(page, /stop notes . succeeded/)
			}
			const row = page.getByRole('row').filter({ hasText: 'on host' }).filter({ has: page.getByRole('button', { name: 'Activate' }) }).last()
			const tag = (await row.getByRole('cell').first().textContent())!.trim()
			await run.click(row.getByRole('button', { name: 'Activate' }))
			await see(page, /activate notes . succeeded/)
			run.notes.push(`activated ${tag}; the App starts on it`)
		},
	},
	{
		id: 3, title: 'Add a domain', run: async (run, round) => {
			const { page } = run
			const domain = `${run.variant.name}.notes-${round}.example.org`
			await run.click(page.getByRole('link', { name: 'notes', exact: true }))
			await run.click(page.getByRole('link', { name: 'Settings', exact: true }))
			await run.fill(page.getByLabel('Domain', { exact: true }), domain)
			await run.click(page.getByRole('button', { name: 'Add domain' }))
			await see(page, 'Publish this DNS TXT record:')
			run.notes.push('publishing the TXT record happens at the DNS provider, outside the admin, and is not counted; the fixture host verifies at once')
			const card = page.locator('[data-slot=card]').filter({ hasText: domain })
			await card.getByRole('button', { name: 'Verify domain' }).waitFor({ timeout: 15_000 })
			await run.click(card.getByRole('button', { name: 'Verify domain' }))
			await see(page, 'Domain connected.')
		},
	},
	{
		id: 4, title: 'Change a secret', run: async run => {
			const { page } = run
			const value = `throwaway-${randomBytes(12).toString('hex')}`
			secrets.add(value)
			await run.click(page.getByRole('link', { name: 'notes', exact: true }))
			await run.click(page.getByRole('link', { name: 'Settings', exact: true }))
			await run.click(page.getByRole('link', { name: 'Secrets', exact: true }))
			await run.fill(page.getByLabel('Replacement for MAIL_API_KEY'), value)
			await run.click(page.getByRole('button', { name: 'Apply configuration' }))
			await see(page, 'The host succeeded and the refreshed configuration is verified as applied.')
		},
	},
	{
		id: 5, title: 'Invite someone', run: async (run, round) => {
			const { page } = run
			await run.click(page.getByRole('link', { name: 'People', exact: true }))
			await run.click(page.getByRole('button', { name: 'Create invitation' }))
			await run.fill(page.getByLabel('Name', { exact: true }), `Ada ${round}`)
			await run.click(page.locator('form').getByRole('button', { name: 'Create invitation' }))
			await see(page, 'Invitation token')
			const token = (await page.locator('span.font-mono.break-all').first().textContent())!.trim()
			secrets.add(token)
			await run.click(page.getByRole('button', { name: 'Copy token' }))
			await see(page, 'Copied')
			run.notes.push('a developer invitation needs a team (the fixture made team web first, not counted); Copy copies the token, and the claim link is shown as a path, so the full URL is put together by hand')
		},
	},
	{
		id: 6, title: 'Create a token', run: async (run, round) => {
			const { page } = run
			await run.click(page.getByRole('link', { name: 'Operator', exact: true }))
			await run.click(page.getByRole('link', { name: 'Tokens', exact: true }))
			await run.fill(page.getByLabel('Name', { exact: true }), `CI ${round}`)
			await run.fill(page.getByRole('combobox', { name: /^App/ }), 'notes')
			await run.click(page.getByRole('button', { name: 'Create token' }))
			await see(page, 'Token shown once')
			const token = (await page.locator('span.font-mono.break-all').first().textContent())!.trim()
			secrets.add(token)
			await run.click(page.getByRole('button', { name: 'Copy token' }))
			await see(page, 'Copied')
			run.notes.push('using the token (`kit deploy` with it) is documented outside the admin')
		},
	},
	{
		id: 7, title: "Read an app's logs", run: async run => {
			const { page } = run
			await run.click(page.getByRole('link', { name: 'notes', exact: true }))
			await run.click(page.getByRole('tab', { name: 'Logs' }))
			await see(page, 'GET /health 200 1ms')
		},
	},
]

const records: Result[] = []
let failed = false

/** Claims the bootstrap invitation with a virtual passkey: a throwaway credential that lives in this browser only. */
const signIn = async (context: BrowserContext, claim: string, variant: Variant) => {
	const page = await context.newPage()
	const cdp = await context.newCDPSession(page)
	await cdp.send('WebAuthn.enable')
	await cdp.send('WebAuthn.addVirtualAuthenticator', {
		options: { protocol: 'ctap2', transport: 'internal', hasResidentKey: true, hasUserVerification: true, isUserVerified: true, automaticPresenceSimulation: true },
	})
	await page.goto(`${origin}${claim}`)
	await audit(page, variant, 'claim')
	await page.getByLabel('Name', { exact: true }).fill('Operator')
	await page.getByLabel('Email', { exact: true }).fill('owner@example.com')
	await page.getByRole('button', { name: 'Create account with a passkey' }).click()
	await page.waitForURL(url => !url.pathname.startsWith('/claim/'), { timeout: 20_000 })
	await settle(page)
	return page
}

/** The team a developer invitation needs, made through the People screen before the tasks. */
const prepare = async (page: Page) => {
	await page.goto(`${origin}/people`)
	await settle(page)
	await page.getByLabel('New team').fill('web')
	await page.getByRole('button', { name: 'Create', exact: true }).click()
	await page.getByLabel('Add an App to web').fill('notes')
	await page.getByRole('button', { name: 'Add app' }).click()
	await page.getByText('nobody yet').waitFor()
}

try {
	const claim = await bootstrap()
	await serve()
	log(`kit dev on ${origin}, fixture host ${HOSTNAME} at ${relative(process.cwd(), root)}`)
	browser = await chromium.launch()
	const context = await browser.newContext({ viewport: { width: 1280, height: 800 }, colorScheme: 'light', bypassCSP: true })
	await context.grantPermissions(['clipboard-read', 'clipboard-write'], { origin })
	await context.addInitScript(install)
	const page = await signIn(context, claim, VARIANTS[0])
	await prepare(page)

	for (const [round, variant] of VARIANTS.entries()) {
		await page.setViewportSize({ width: variant.width, height: variant.height })
		await page.emulateMedia({ colorScheme: variant.scheme })
		const checked = new Set<string>()

		const guest = await browser.newContext({ viewport: { width: variant.width, height: variant.height }, colorScheme: variant.scheme, bypassCSP: true })
		await guest.addInitScript(install)
		const login = await guest.newPage()
		await login.goto(`${origin}/login`)
		await audit(login, variant, 'login')
		await guest.close()

		for (const task of TASKS) {
			await page.goto(`${origin}/`)
			const run = new Run(page, variant, checked)
			// Every task starts on the Apps screen, already loaded.
			await run.visit()
			run.audited = 0
			const started = performance.now()
			try {
				await task.run(run, round + 1)
			} catch (error) {
				failed = true
				run.outcome = 'failed'
				run.notes.push(`failed: ${(error as Error).message.split('\n')[0]}`)
				log(`task ${task.id} (${variant.name}) failed: ${(error as Error).message.split('\n')[0]}`)
			}
			const seconds = (performance.now() - started - run.audited) / 1000
			await audit(page, variant, `task-${task.id}-end`)
			records.push({ id: task.id, title: task.title, variant: variant.name, outcome: run.outcome, clicks: run.clicks, fields: run.fields, keys: run.keys, seconds, pages: run.pages, docs: run.docs, notes: run.notes })
			log(`task ${task.id} (${variant.name}): ${run.clicks} clicks, ${run.fields} fields, ${run.keys} keys, ${seconds.toFixed(1)} s`)
		}
	}
} catch (error) {
	failed = true
	log(`harness failed: ${(error as Error).stack ?? error}`)
} finally {
	await stop()
}

const count = (items: unknown[]) => items.length === 0 ? 'pass' : String(items.length)
const serious = (audit: Audit) => audit.axe.filter(violation => violation.impact === 'serious' || violation.impact === 'critical').length
const report = [
	'# Admin walkthrough',
	'',
	`Run ${new Date().toISOString()} against \`kit dev\` on a fixture host. Steps are clicks (a field counts one click to focus it) and fields typed; keystrokes are the characters typed. Time is the automated run without its plays, host answers and page loads included; it is not a person's time.`,
	'',
	'## Tasks',
	'',
	'| Task | Variant | Outcome | Clicks | Fields | Keys | Time (s) | Pages | Docs | Notes |',
	'| --- | --- | --- | --: | --: | --: | --: | --- | --- | --- |',
	...records.map(record => `| ${record.id}. ${record.title} | ${record.variant} | ${record.outcome} | ${record.clicks} | ${record.fields} | ${record.keys} | ${record.seconds.toFixed(1)} | ${record.pages.join(', ')} | ${record.docs} | ${record.notes.join('; ')} |`),
	'',
	'## Plays',
	'',
	'Failures per page state (pass when none). Focus counts the Tab stops checked and those that failed.',
	'',
	'| Variant | Page | Focus | Target size | Reflow 320 | Reduced motion | Forced colours | axe (serious or critical / all) | Capture |',
	'| --- | --- | --- | --- | --- | --- | --- | --- | --- |',
	...audits.map(entry => `| ${entry.variant} | ${entry.label} (${entry.path}) | ${entry.focus.failures.length} of ${entry.focus.checked} | ${count(entry.target)} | ${count(entry.reflow)} | ${count(entry.motion)} | ${count(entry.forced)} | ${serious(entry)} / ${entry.axe.length} | ${entry.capture} |`),
	'',
]
writeFileSync(join(out, 'results.json'), redact(JSON.stringify({ origin, host: HOSTNAME, records, audits }, null, '\t')) + '\n')
writeFileSync(join(out, 'report.md'), redact(report.join('\n')))

// A last guard: no credential in any text the run wrote.
const texts = (dir: string): string[] => readdirSync(dir).flatMap(name => {
	const path = join(dir, name)
	return statSync(path).isDirectory() ? texts(path) : /\.(json|md|log)$/.test(name) ? [path] : []
})
for (const path of texts(out)) {
	const text = readFileSync(path, 'utf8')
	for (const value of secrets) if (text.includes(value)) throw new Error(`A credential reached ${path}`)
}
log(`report: ${join(out, 'report.md')}`)
process.exitCode = failed ? 1 : 0
