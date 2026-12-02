// The admin task walkthrough: the seven tasks an operator comes to the admin
// for, driven through the real screens with Playwright against `kit dev` on a
// fixture host, in light, dark and 390 px. Each task records its clicks,
// fields and keystrokes, time, pages and whether documentation was needed,
// and every page it visits gets the screens plays and a capture.
//
// Usage (see README.md): node tests/walkthrough/run.ts [--out <new directory>]

import { execFileSync, spawn } from 'node:child_process'
import { generateKeyPairSync, randomBytes } from 'node:crypto'
import { existsSync, mkdirSync, readFileSync, readdirSync, rmSync, statSync, writeFileSync } from 'node:fs'
import { createServer } from 'node:net'
import { join, relative, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import { chromium, type Browser, type BrowserContext, type Locator, type Page } from 'playwright'
import { HOSTNAME, world } from './host.ts'
import { install, type Plays } from './plays.ts'

const app = fileURLToPath(new URL('../../', import.meta.url))
const sourceKit = join(app, 'node_modules/ajo-kit/bin/kit.ts')
const [runner, kit] = existsSync(sourceKit)
	? [join(app, 'node_modules/.bin/tsx'), sourceKit]
	: [process.execPath, join(app, 'node_modules/ajo-kit/dist/bin/kit.js')]
const at = process.argv.indexOf('--out')
if (at > 0 && !process.argv[at + 1]) throw new Error('Usage: node tests/walkthrough/run.ts [--out <new directory>]')
const out = resolve(at > 0 ? process.argv[at + 1] : join(app, '.tmp/walkthrough', new Date().toISOString().replace(/[:.]/g, '-')))
if (existsSync(out)) throw new Error(`The output directory already exists: ${out}`)
mkdirSync(out, { recursive: true })

// Every credential the run sees. None may reach a capture, a log or the report.
const secrets = new Set<string>()
const redact = (text: string) => [...secrets].reduce((result, secret) => result.split(secret).join('[redacted]'), text).replace(/ajoinv_[\w-]+/g, '[redacted]')
/** A one-time credential the admin shows: 32 random bytes in base64url, prefixed on invitations. */
const CREDENTIAL = /^(?:ajoinv_)?[\w-]{43}$/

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
	execFileSync(runner, [kit, 'migrate', 'up', '-d', process.env.DATABASE_PATH!], { cwd: app, stdio: ['ignore', 'ignore', 'inherit'] })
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
	server = spawn(runner, [kit, 'dev', '-p', String(port)], { cwd: app, env: process.env, stdio: ['ignore', 'pipe', 'pipe'] })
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

/** The absolute module paths a module Vite served imports: static, dynamic and side-effect imports. */
const IMPORTS = /\b(?:from|import)\s*\(?\s*["'](\/[^"']+)["']/g
/** What Vite logs when it re-optimizes dependencies under an open page and reloads it. */
const RELOAD = 'optimized dependencies changed'

/**
 * Warms Vite's dependency cache before anything counts. A cold `kit dev`
 * optimizes a dependency the first time a module imports it and reloads the
 * open page, which would land mid-task. This requests the client's whole
 * module graph from its entry, as a browser would: every route through the
 * route table, the modules a page imports on first use, and each optimized
 * dependency, whose request waits for the optimizer. Vite answers 504 for a
 * dependency a newer optimization replaced, so a pass is repeated until it
 * meets the same graph as the pass before, without a 504.
 */
const warm = async () => {
	let before = ''
	for (let pass = 1; pass <= 5; pass++) {
		const seen = new Set<string>()
		const queue = ['/src/client']
		let stale = false
		while (queue.length) {
			const path = queue.pop()!
			if (seen.has(path)) continue
			seen.add(path)
			const response = await fetch(`${origin}${path}`)
			const text = await response.text()
			if (response.status === 504) stale = true
			else if (!response.ok) throw new Error(`Warming Vite: ${path} answered ${response.status}`)
			else for (const [, found] of text.matchAll(IMPORTS)) queue.push(found!)
		}
		const graph = [...seen].sort().join('\n')
		if (!stale && graph === before) return log(`Vite warmed in ${pass} passes over ${seen.size} modules`)
		before = graph
	}
	throw new Error('Vite still optimized dependencies after five passes over the client graph')
}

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
	/** capped: the page has more Tab stops than the walk takes. */
	focus: { stops: number; checked: number; failures: string[]; capped: boolean }
	target: string[]
	reflow: string[]
	motion: string[]
	forced: string[]
	axe: Violation[]
	/** A modal layer's focus return once it closes; absent where no modal layer was open. */
	back?: string[]
}

const audits: Audit[] = []
const axe = readFileSync(join(app, 'node_modules/axe-core/axe.min.js'), 'utf8')
/** The page's window, with the plays `install` defines. */
type Tab = Window & { __plays: Plays }
/** Waits for the route's data: no loading frame, and the live stream a moment to land. */
const settle = async (page: Page) => {
	await page.waitForFunction(() => !document.querySelector('[aria-busy="true"]'), undefined, { timeout: 15_000 })
	await page.waitForTimeout(300)
	// And for running transitions, up to a second: in dev the stylesheet
	// arrives after the first paint, and a capture mid-transition shows states
	// nobody sees. A transition that never settles does not hold the run.
	await page.evaluate(() => Promise.race([
		Promise.all(document.getAnimations().filter(animation => animation instanceof CSSTransition).map(animation => animation.finished.catch(() => undefined))),
		new Promise(done => setTimeout(done, 1_000)),
	]))
}

let captures = 0
/** The most Tab stops one page state walks. */
const WALK = 120

/**
 * Plays the page state and captures it, the full page or, for an open layer,
 * the viewport it covers. The capture masks every element the plays mark as
 * showing a credential; after a task failed, when the page may show one the
 * run never registered, it also masks every alert and code block.
 */
const audit = async (page: Page, variant: Variant, label: string, threw = false, layer = false) => {
	await settle(page)
	// From the start, as the page arrives: a Tab walk leaves the page scrolled,
	// and a scrolled capture paints the sticky bar mid-page over content that no
	// pointer reaches under it. It also leaves scroll regions scrolled, a table
	// sideways past its first columns: each starts at its start for the capture
	// and goes back after it, so the plays measure the regions as the walk left them.
	await page.evaluate(() => scrollTo(0, 0))
	const regions = await page.evaluateHandle(() => [...document.querySelectorAll('*')]
		.filter(element => element.scrollLeft || element.scrollTop)
		.map(element => {
			const at = [element, element.scrollLeft, element.scrollTop] as const
			element.scrollTo({ left: 0, top: 0, behavior: 'instant' })
			return at
		}))
	const path = new URL(page.url()).pathname.replace(/^\/claim\/.+$/, '/claim/[token]')
	const capture = join('captures', variant.name, `${String(++captures).padStart(3, '0')}-${label}.png`)
	mkdirSync(join(out, 'captures', variant.name), { recursive: true })
	await page.evaluate(values => (window as unknown as Tab).__plays.hide(values), [...secrets])
	const mask = [page.locator('[data-walkthrough-secret]'), ...(threw ? [page.locator('[role=alert], code, pre')] : [])]
	await page.screenshot({ path: join(out, capture), fullPage: !layer, mask, maskColor: '#808080' })
	await regions.evaluate(moved => { for (const [element, left, top] of moved) element.scrollTo({ left, top, behavior: 'instant' }) })
	await regions.dispose()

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
	for (let index = 0; index < Math.min(stops + 2, WALK); index++) {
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

	const entry: Audit = { variant: variant.name, label, path, capture, focus: { stops, checked, failures, capped: stops + 2 > WALK }, target, reflow, motion, forced, axe: axeResult }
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

	/** Follows a sidebar link, opening the sidebar first where a phone keeps it in a drawer. */
	async nav(name: string) {
		const link = this.page.getByRole('link', { name, exact: true })
		if (!await link.isVisible()) {
			await this.page.getByRole('button', { name: 'Sections' }).click()
			this.clicks++
		}
		await this.click(link)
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

/** The claim token of the last invitation task 5 made, which the variant's claim page is played on. */
let invitation: string | undefined

/**
 * Copies a one-time credential with the alert's own button, reads it back
 * from the clipboard and registers it, then checks the alert shows exactly
 * that value. A credential that is not token-shaped fails the run, because
 * captures before its registration mask it by shape.
 */
const copy = async (run: Run, alert: Locator) => {
	await run.click(alert.getByRole('button', { name: 'Copy token' }))
	await see(run.page, 'Copied')
	const value = await run.page.evaluate(() => navigator.clipboard.readText())
	if (!value) throw new Error('Copy token put nothing on the clipboard')
	secrets.add(value)
	if (!CREDENTIAL.test(value)) throw new Error('The copied credential is not token-shaped')
	await alert.getByText(value, { exact: true }).waitFor()
	return value
}

const TASKS: Task[] = [
	{
		id: 1, title: 'See if everything is healthy', run: async run => {
			const { page } = run
			await see(page, 'Live')
			// The overview says it on arrival: a health chip and one sentence, then the metrics.
			const health = page.locator('main header')
			await health.getByText(/^(Healthy|Needs attention)$/).waitFor()
			await page.getByText('CPU busy').waitFor()
			run.notes.push(`the overview reads "${(await health.getByText(/^(Healthy|Needs attention)$/).textContent())?.trim()}: ${(await health.locator('p').textContent())?.trim()}" and shows the host metrics on arrival`)
		},
	},
	{
		id: 2, title: 'Deploy or activate a version', run: async run => {
			const { page } = run
			run.outcome = 'partly'
			run.docs = 'yes'
			await run.click(page.getByRole('link', { name: 'notes', exact: true }))
			await page.getByRole('button', { name: 'Deploy', exact: true }).waitFor()
			run.notes.push('deploying a new version is `pnpm kit deploy` from the App\'s checkout, outside the admin: the page\'s Deploy dialog shows the command to copy (not counted), and a first deploy still needs the plugin\'s README; activation is measured')
			// The host replaces a running App as a deploy does: no Stop comes first.
			const running = await page.locator('main header').getByText(/^Up /).count() > 0
			await run.click(page.getByRole('tab', { name: 'Versions' }))
			// A version older than the newest, which asks before it activates. The
			// match is case-sensitive: the confirmation's text says "newest" too.
			const row = page.getByRole('row').filter({ has: page.getByRole('button', { name: /^Activate v/ }) }).filter({ hasNotText: /Newest/ }).last()
			const tag = (await row.locator('bdi').first().textContent())!.trim()
			await run.click(row.getByRole('button', { name: /^Activate v/ }))
			await run.click(page.getByRole('alertdialog').getByRole('button', { name: `Activate ${tag}`, exact: true }))
			await see(page, `Activated ${tag}`)
			run.notes.push(`activated ${tag}, older than the newest, through its confirmation ${running ? 'while the App runs, with no Stop first' : 'while the App is stopped'}; the App runs it`)
		},
	},
	{
		id: 3, title: 'Add a domain', run: async (run, round) => {
			const { page } = run
			const domain = `notes-${round}.example.org`
			await run.click(page.getByRole('link', { name: 'notes', exact: true }))
			await run.click(page.getByRole('link', { name: 'Domains', exact: true }))
			await run.click(page.getByRole('button', { name: 'Add domain' }))
			const dialog = page.getByRole('dialog')
			// The dialog (a drawer on a phone) opens on its one field: typing takes no click.
			await page.waitForFunction(element => element === document.activeElement, await dialog.getByLabel('Domain', { exact: true }).elementHandle(), { timeout: 5_000 })
			await page.keyboard.type(domain)
			run.fields++
			run.keys += domain.length
			await run.click(dialog.getByRole('button', { name: 'Add domain' }))
			await see(page, `_ajo.${domain}`)
			run.notes.push('the dialog focuses its field, so the domain is typed without a click; publishing the TXT record happens at the DNS provider, outside the admin, and is not counted; the fixture host verifies at once')
			await run.click(dialog.getByRole('button', { name: 'Verify domain' }))
			await see(page, 'Domain connected.')
		},
	},
	{
		id: 4, title: 'Change a secret', run: async run => {
			const { page } = run
			const value = `throwaway-${randomBytes(12).toString('hex')}`
			secrets.add(value)
			await run.click(page.getByRole('link', { name: 'notes', exact: true }))
			await run.click(page.getByRole('link', { name: 'Secrets', exact: true }))
			await run.click(page.getByRole('button', { name: 'Change MAIL_API_KEY' }))
			const dialog = page.getByRole('dialog')
			// The dialog opens on its one empty field: typing takes no click.
			await page.waitForFunction(element => element === document.activeElement, await dialog.getByLabel('New value', { exact: true }).elementHandle(), { timeout: 5_000 })
			await page.keyboard.type(value)
			run.fields++
			run.keys += value.length
			await run.click(dialog.getByRole('button', { name: 'Change secret' }))
			await see(page, 'The host succeeded and the refreshed configuration is verified as applied.')
			run.notes.push('the change dialog focuses its empty field, so the value is typed without a click')
		},
	},
	{
		id: 5, title: 'Invite someone', run: async run => {
			const { page } = run
			await run.nav('People')
			await run.click(page.getByRole('button', { name: 'Invite someone' }))
			// Every field has a default: a developer on the first team, no name.
			const dialog = page.getByRole('dialog', { name: 'Invite someone' })
			await run.click(dialog.getByRole('button', { name: 'Create invitation' }))
			await see(page, 'Invitation ready')
			// Copy gives the full claim link: its token is registered before
			// anything else is written, and the link must be this admin's.
			const ready = page.getByRole('dialog', { name: 'Invitation ready' })
			await run.click(ready.getByRole('button', { name: 'Copy link' }))
			await see(page, 'Copied')
			const link = new URL(await page.evaluate(() => navigator.clipboard.readText()))
			const token = link.pathname.slice('/claim/'.length)
			secrets.add(token)
			if (link.origin !== origin || !link.pathname.startsWith('/claim/') || !CREDENTIAL.test(token)) throw new Error('Copy link did not copy a claim URL of this admin')
			await ready.getByText(link.href, { exact: true }).waitFor()
			invitation = token
			run.notes.push('the fixture made team web first, not counted; Copy link copies the full claim URL')
		},
	},
	{
		id: 6, title: 'Create a token', run: async (run, round) => {
			const { page } = run
			await run.nav('Access tokens')
			await run.fill(page.getByLabel('Name', { exact: true }), `CI ${round}`)
			await run.fill(page.getByRole('combobox', { name: /^App/ }), 'notes')
			await run.click(page.getByRole('button', { name: 'Create token' }))
			await see(page, 'You will not see it again')
			await copy(run, page.getByRole('group', { name: 'New token' }))
			run.notes.push('using the token (`kit deploy` with it) is documented outside the admin')
		},
	},
	{
		id: 7, title: "Read an app's logs", run: async run => {
			const { page } = run
			await run.click(page.getByRole('link', { name: 'notes', exact: true }))
			await run.click(page.getByRole('tab', { name: 'Logs' }))
			await page.getByRole('log', { name: 'Log of notes' }).getByText('GET /health 200 1ms').waitFor()
			await see(page, 'GET /health 200 1ms')
			const following = await page.getByRole('switch', { name: 'Follow new lines' }).isChecked()
			run.notes.push(`the log reads on the navy viewer, ${following ? 'following new lines' : 'not following'}, with search over the lines in view`)
		},
	},
]

const records: Result[] = []
let failed = false
/** The server log's length once Vite was warm: a reload after it would have landed under a counted task. */
let warmed: number | undefined

/** Every page route in the source tree, with whether it is public (played signed out). */
const ROUTES = readdirSync(join(app, 'src'), { recursive: true, encoding: 'utf8' })
	.filter(file => /(?:^|\/)page\.tsx$/.test(file))
	.map(file => ({
		route: `/${file.slice(0, -'page.tsx'.length)}`.replace(/\([^)]+\)\//g, '').replace(/(.)\/$/, '$1'),
		public: file.startsWith('(public)/'),
	}))
/** The routes a variant could not play, as `<variant> <route>`. */
const unplayed: string[] = []

/** A route's path with the fixture's values for its parameters, or undefined when one has no value. */
const locate = (route: string, values: Record<string, string | undefined>) =>
	[...route.matchAll(/\[(\w+)\]/g)].every(([, key]) => values[key!]) ? route.replace(/\[(\w+)\]/g, (_, key: string) => values[key]!) : undefined

/**
 * Loads every public or signed-in route with a full page load, before
 * anything counts: `kit dev` adds a Playa family's classes to the stylesheet
 * only once a module that imports the family is transformed, so a route first
 * reached by a client navigation would paint unstyled and restyle under a task.
 */
const preload = async (page: Page, open: boolean, values: Record<string, string | undefined>) => {
	const routes = ROUTES.filter(entry => entry.public === open).map(entry => entry.route)
	for (const route of routes) {
		const path = locate(route, values)
		if (!path) throw new Error(`Warming: no fixture value for a parameter of ${route}`)
		await page.goto(`${origin}${path}`)
		await settle(page)
		// A redirect (to the sign-in, say) would leave the route unrendered.
		const landed = new URL(page.url()).pathname
		if (landed !== path) throw new Error(`Warming: ${route} led to ${landed}`)
	}
	log(`loaded every ${open ? 'public' : 'signed-in'} route in full: ${routes.join(', ')}`)
}

/** Plays, once per variant, every page route no task or sign-in reached, with the fixture's values for its parameters. */
const remaining = async (page: Page, guest: Page, variant: Variant) => {
	const values = { name: 'notes', token: invitation }
	for (const { route, public: open } of ROUTES) {
		const pattern = new RegExp(`^${route.replace(/\[\w+\]/g, '[^/]+')}$`)
		if (audits.some(entry => entry.variant === variant.name && pattern.test(entry.path))) continue
		const path = locate(route, values)
		if (!path) {
			unplayed.push(`${variant.name} ${route}`)
			continue
		}
		const target = open ? guest : page
		await target.goto(`${origin}${path}`)
		await audit(target, variant, route.slice(1).replace(/[/[\]]+/g, '-').replace(/-$/, '') || 'overview')
	}
}

type Layer = { label: string; path: string; phone?: boolean; open: (page: Page) => Promise<void> }

/** Clicks the control that opens a modal layer, marked for the focus-return play. */
const press = async (trigger: Locator) => {
	await trigger.evaluate(element => element.setAttribute('data-walkthrough-trigger', ''))
	await trigger.click()
}

/** Opens a dialog from its button and waits for it. */
const opens = (name: string, role: 'dialog' | 'alertdialog' = 'dialog') => async (page: Page) => {
	await press(page.getByRole('button', { name, exact: true }).first())
	await page.getByRole(role).waitFor()
}

/** Shows one of the App page's tab panels. */
const tab = (name: string) => async (page: Page) => {
	await page.getByRole('tab', { name, exact: true }).click()
	await page.getByRole('tabpanel', { name }).waitFor()
}

/**
 * The open layers and tab panels no task leaves on screen: the command search,
 * the phone's navigation drawer, the App page's other tabs, its Deploy dialog
 * and Activate confirmation, the settings pages' add, change and remove
 * layers, and the Invite dialog's form. Each opens on a fresh load of its page.
 */
const LAYERS: Layer[] = [
	{ label: 'search', path: '/', open: opens('Search') },
	{
		label: 'sections', path: '/', phone: true, open: async page => {
			await press(page.getByRole('button', { name: 'Sections' }))
			await page.getByRole('link', { name: 'People', exact: true }).waitFor()
		},
	},
	{ label: 'app-environments', path: '/apps/notes', open: tab('Environments') },
	{ label: 'app-data', path: '/apps/notes', open: tab('Data') },
	{ label: 'deploy', path: '/apps/notes', open: opens('Deploy') },
	{
		label: 'activate', path: '/apps/notes', open: async page => {
			await tab('Versions')(page)
			// A version older than the newest: the newest activates without asking.
			const row = page.getByRole('row').filter({ has: page.getByRole('button', { name: /^Activate v/ }) }).filter({ hasNotText: /Newest/ }).last()
			await press(row.getByRole('button', { name: /^Activate v/ }))
			await page.getByRole('alertdialog').waitFor()
		},
	},
	{ label: 'domain-add', path: '/apps/notes/settings/domains', open: opens('Add domain') },
	{
		label: 'domain-remove', path: '/apps/notes/settings/domains', open: async page => {
			await press(page.getByRole('button', { name: /^Remove / }).first())
			await page.getByRole('alertdialog').waitFor()
		},
	},
	{ label: 'secret-add', path: '/apps/notes/settings/secrets', open: opens('Add secret') },
	{ label: 'secret-change', path: '/apps/notes/settings/secrets', open: opens('Change MAIL_API_KEY') },
	{ label: 'secret-remove', path: '/apps/notes/settings/secrets', open: opens('Remove MAIL_API_KEY', 'alertdialog') },
	{ label: 'invite', path: '/people', open: opens('Invite someone') },
]

/**
 * Closes the open modal layer twice, first with Escape from inside it, then,
 * reopened, with a pointer on its own Cancel, Close or Done control (on its
 * backdrop when it has none, as the phone's navigation drawer). Each time
 * focus must land on the control that opened it: with the one focus ring
 * after the key, without it after the pointer.
 */
const returns = async (page: Page) => {
	const problems: string[] = []
	const open = page.locator('dialog[open]')
	for (const keyboard of [true, false]) {
		if (!await open.count()) {
			problems.push(`the layer was not open for the ${keyboard ? 'key' : 'pointer'} close`)
			break
		}
		if (keyboard) {
			await page.keyboard.press('Tab')
			await page.keyboard.press('Escape')
		} else {
			const close = open.getByRole('button', { name: /^(?:Cancel|Close|Done)$/ })
			if (await close.count()) await close.first().click()
			else await page.mouse.click(page.viewportSize()!.width - 8, page.viewportSize()!.height / 2)
		}
		await page.waitForFunction(() => !document.querySelector('dialog[open]'), undefined, { timeout: 5_000 })
		// Where focus rests by the frame after the close, which is what a person sees.
		await page.evaluate(() => new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done))))
		const problem = await page.evaluate(keyboard => (window as unknown as Tab).__plays.returned(keyboard), keyboard)
		if (problem) problems.push(problem)
		if (keyboard) {
			await page.locator('[data-walkthrough-trigger]').click()
			await open.first().waitFor()
			await settle(page)
		}
	}
	return problems
}

/** Plays and captures every layer in LAYERS, once per variant, without counting, then a modal one's focus return. */
const layers = async (page: Page, variant: Variant) => {
	for (const layer of LAYERS) {
		if (layer.phone && variant.name !== 'mobile') continue
		await page.goto(`${origin}${layer.path}`)
		await settle(page)
		await layer.open(page)
		await audit(page, variant, `layer-${layer.label}`, false, true)
		if (await page.locator('[data-walkthrough-trigger]').count()) audits.at(-1)!.back = (await returns(page)).map(redact)
	}
}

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

/**
 * The public pages' error states, played signed out: a sign-in with a passkey
 * this panel never registered (a throwaway key in the guest's own virtual
 * authenticator, which the server refuses), and an invitation link that
 * claims nothing.
 */
const refusals = async (guest: Page, variant: Variant) => {
	const cdp = await guest.context().newCDPSession(guest)
	await cdp.send('WebAuthn.enable')
	const { authenticatorId } = await cdp.send('WebAuthn.addVirtualAuthenticator', {
		options: { protocol: 'ctap2', transport: 'internal', hasResidentKey: true, hasUserVerification: true, isUserVerified: true, automaticPresenceSimulation: true },
	})
	const { privateKey } = generateKeyPairSync('ec', { namedCurve: 'P-256' })
	await cdp.send('WebAuthn.addCredential', {
		authenticatorId,
		credential: {
			credentialId: randomBytes(16).toString('base64'),
			isResidentCredential: true,
			rpId: 'localhost',
			privateKey: privateKey.export({ format: 'der', type: 'pkcs8' }).toString('base64'),
			userHandle: randomBytes(16).toString('base64'),
			signCount: 0,
		},
	})
	await guest.goto(`${origin}/login`)
	await settle(guest)
	await guest.getByRole('button', { name: 'Sign in with a passkey' }).click()
	await see(guest, 'Not signed in')
	await audit(guest, variant, 'login-refused')
	await guest.goto(`${origin}/claim/unknown`)
	await audit(guest, variant, 'claim-unavailable')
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
	await warm()
	warmed = serverLog.join('').length
	browser = await chromium.launch()
	// The public routes load signed out, the claim page on the Owner's still unclaimed invitation.
	const stranger = await browser.newContext()
	await preload(await stranger.newPage(), true, { token: claim.slice('/claim/'.length) })
	await stranger.close()
	const context = await browser.newContext({ viewport: { width: 1280, height: 800 }, colorScheme: 'light', bypassCSP: true })
	// Read: `copy` reads back what Copy token wrote.
	await context.grantPermissions(['clipboard-read', 'clipboard-write'], { origin })
	await context.addInitScript(install)
	const page = await signIn(context, claim, VARIANTS[0])
	await preload(page, false, { name: 'notes' })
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

		for (const task of TASKS) {
			await page.goto(`${origin}/`)
			const run = new Run(page, variant, checked)
			let threw = false
			// Every task starts on the overview, already loaded.
			await run.visit()
			run.audited = 0
			const started = performance.now()
			try {
				await task.run(run, round + 1)
			} catch (error) {
				failed = true
				threw = true
				run.outcome = 'failed'
				run.notes.push(`failed: ${(error as Error).message.split('\n')[0]}`)
				log(`task ${task.id} (${variant.name}) failed: ${(error as Error).message.split('\n')[0]}`)
			}
			const seconds = (performance.now() - started - run.audited) / 1000
			await audit(page, variant, `task-${task.id}-end`, threw)
			records.push({ id: task.id, title: task.title, variant: variant.name, outcome: run.outcome, clicks: run.clicks, fields: run.fields, keys: run.keys, seconds, pages: run.pages, docs: run.docs, notes: run.notes })
			log(`task ${task.id} (${variant.name}): ${run.clicks} clicks, ${run.fields} fields, ${run.keys} keys, ${seconds.toFixed(1)} s`)
		}
		await remaining(page, login, variant)
		await layers(page, variant)
		await refusals(login, variant)
		await guest.close()
	}
} catch (error) {
	failed = true
	log(`harness failed: ${(error as Error).stack ?? error}`)
} finally {
	await stop()
}

if (warmed !== undefined && serverLog.join('').slice(warmed).includes(RELOAD)) {
	failed = true
	log('Vite reloaded the page after warming; the counts may include a reload')
}

const count = (items: unknown[]) => items.length === 0 ? 'pass' : String(items.length)
const serious = (audit: Audit) => audit.axe.filter(violation => violation.impact === 'serious' || violation.impact === 'critical').length
const total = (measure: (audit: Audit) => number) => audits.reduce((sum, entry) => sum + measure(entry), 0)
// Each play's failures over every page state: the run fails on any of them.
const plays: Array<[string, number, string]> = [
	['focus', total(entry => entry.focus.failures.length), `of ${total(entry => entry.focus.checked)} Tab stops`],
	['target size', total(entry => entry.target.length), 'targets'],
	['reflow 320', total(entry => entry.reflow.length), 'page states'],
	['reduced motion', total(entry => entry.motion.length), 'motions'],
	['forced colours', total(entry => entry.forced.length), 'elements'],
	['focus return', total(entry => entry.back?.length ?? 0), `of ${audits.filter(entry => entry.back).length * 2} closes of modal layers`],
	['axe', total(serious), 'serious or critical violations'],
	['coverage', unplayed.length, `routes not played${unplayed.length ? `: ${unplayed.join(', ')}` : ''}`],
]
const line = ([play, failures, unit]: [string, number, string]) => `${play}: ${failures ? 'fail' : 'pass'}, ${failures} ${unit}`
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
	'Every play must pass on every page state, and axe may find nothing serious or critical; the run fails otherwise.',
	'',
	...plays.map(play => `- ${line(play)}`),
	'',
	`Failures per page state (pass when none). Focus counts the Tab stops checked and those that failed; the walk stops at ${WALK} stops.`,
	'',
	'| Variant | Page | Focus | Target size | Reflow 320 | Reduced motion | Forced colours | Focus return | axe (serious or critical / all) | Capture |',
	'| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |',
	...audits.map(entry => `| ${entry.variant} | ${entry.label} (${entry.path}) | ${entry.focus.failures.length} of ${entry.focus.checked}${entry.focus.capped ? ` (capped at ${WALK})` : ''} | ${count(entry.target)} | ${count(entry.reflow)} | ${count(entry.motion)} | ${count(entry.forced)} | ${entry.back ? count(entry.back) : ''} | ${serious(entry)} / ${entry.axe.length} | ${entry.capture} |`),
	'',
]
writeFileSync(join(out, 'results.json'), redact(JSON.stringify({ origin, host: HOSTNAME, records, audits }, null, '\t')) + '\n')
writeFileSync(join(out, 'report.md'), redact(report.join('\n')))

// A last guard: no credential in any text the run wrote.
const texts = (dir: string): string[] => readdirSync(dir).flatMap(name => {
	const path = join(dir, name)
	return statSync(path).isDirectory() ? texts(path) : /\.(json|md|log)$/.test(name) ? [path] : []
})
// A description cut short keeps only a prefix, so a 16-character prefix counts as the credential.
for (const path of texts(out)) {
	const text = readFileSync(path, 'utf8')
	if (/ajoinv_[\w-]/.test(text) || [...secrets].some(value => text.includes(value.slice(0, 16)))) throw new Error(`A credential reached ${path}`)
}
for (const play of plays) log(line(play))
log(`report: ${join(out, 'report.md')}`)
process.exitCode = failed || plays.some(([, failures]) => failures > 0) ? 1 : 0
