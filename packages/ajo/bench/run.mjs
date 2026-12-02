// Ajo bench: js-framework-benchmark's keyed operations, measured its way (renderer trace from
// the click to the paint commit, same throttling, warmups, samples and checks), in one runner.
import { execFileSync } from 'node:child_process'
import { createServer } from 'node:http'
import fs from 'node:fs/promises'
import os from 'node:os'
import path from 'node:path'
import zlib from 'node:zlib'
import { fileURLToPath } from 'node:url'
import { transformFileAsync } from '@babel/core'
import inferno from 'babel-plugin-inferno'
import solid from 'babel-preset-solid'
import { build } from 'esbuild'
import { chromium } from 'playwright-core'

const dir = path.dirname(fileURLToPath(import.meta.url))
const root = path.resolve(dir, '..')
const out = path.join(dir, '.dist')
const base = path.join(out, 'base')
const bootstrap = path.join(dir, 'node_modules', 'bootstrap', 'dist')
const arg = args(process.argv.slice(2))
const port = +arg.port || 7357
const timeout = 20000
const viewport = { width: 1280, height: 800 }
const categories = ['devtools.timeline', 'disabled-by-default-devtools.timeline', 'blink.user_timing']
const flags = ['--js-flags=--expose-gc', '--enable-benchmarking', '--no-first-run', '--disable-extensions', '--window-size=1280,800']
const gc = "window.gc({ type: 'major', execution: 'sync', flavor: 'last-resort' })"

// Subjects: jsfb ports plus Ajo from the working tree. Babel runs first where jsfb compiles with a Babel plugin.
const subjects = {
	ajo: { entry: 'ajo.jsx', jsx: 'automatic', jsxImportSource: 'ajo', ajo: root },
	vanilla: { entry: 'vanilla.js' },
	crank: { entry: 'crank.jsx', jsx: 'transform', jsxFactory: 'createElement' },
	inferno: { entry: 'inferno.jsx', babel: { plugins: [[inferno, { imports: true }]] } },
	solid: { entry: 'solid.jsx', babel: { presets: [[solid, { generate: 'dom' }]] } },
	preact: { entry: 'preact.jsx', jsx: 'transform', jsxFactory: 'h' },
	react: { entry: 'react.jsx', jsx: 'automatic', jsxImportSource: 'react' },
}

// Selectors and checks as in jsfb webdriver-ts/src/benchmarksPlaywright.ts.
const row = (r, c) => `tbody>tr:nth-of-type(${r})` + (c ? `>td:nth-of-type(${c})` : '')
const label = r => `${row(r, 2)}>a`
const icon = r => `${row(r, 3)}>a>span:nth-of-type(1)`
const click = selector => ['click', selector]
const text = (selector, value) => ['text', selector, String(value)]
const bangs = (selector, count) => ['label', selector, count]
const exists = selector => ['exists', selector]
const missing = selector => ['missing', selector]
const has = (selector, name) => ['class', selector, name]
const count = (selector, value) => ['count', selector, value]
const rows = value => count('tbody>tr', value)
const times = (n, fn) => Array.from({ length: n }, (_, i) => fn(i)).flat()
const warm = times(5, i => [click('#run'), text(row(1, 1), i * 1000 + 1), click('#clear'), missing(row(1000, 1))])

// The nine jsfb CPU benchmarks (01..09) with jsfb's slowdown, warmups, sample counts and score weights.
const cpu = [
	{ id: 'create', jsfb: '01_run1k', title: 'create 1,000 rows', slowdown: 1, samples: 15, weight: 0.64280248137063,
		init: warm, run: '#run', done: [text(row(1000, 1), 6000)], verify: [rows(1000), text(row(1, 1), 5001), count('tr.danger', 0)] },
	{ id: 'replace', jsfb: '02_replace1k', title: 'replace all 1,000 rows', slowdown: 1, samples: 15, weight: 0.5607178150466176,
		init: times(5, i => [click('#run'), text(row(1, 1), i * 1000 + 1)]), run: '#run', done: [text(row(1, 1), 5001)], verify: [rows(1000), text(row(1000, 1), 6000)] },
	{ id: 'update', jsfb: '03_update10th1k_x16', title: 'update every 10th of 1,000 rows', slowdown: 4, samples: 15, weight: 0.5643800750716564,
		init: [click('#run'), exists(row(1000, 1)), ...times(3, i => [click('#update'), bangs(label(991), i + 1)])],
		run: '#update', done: [bangs(label(991), 4)], verify: [rows(1000), bangs(label(1), 4), bangs(label(2), 0), bangs(label(1000), 0)] },
	{ id: 'select', jsfb: '04_select1k', title: 'select a row', slowdown: 4, samples: 25, weight: 0.1925635870170522,
		init: [click('#run'), text(row(1000, 1), 1000), click(label(5)), has(row(5), 'danger'), count('tbody>tr.danger', 1)],
		run: label(2), done: [has(row(2), 'danger')], verify: [rows(1000), count('tbody>tr.danger', 1)] },
	{ id: 'swap', jsfb: '05_swap1k', title: 'swap 2 of 1,000 rows', slowdown: 4, samples: 15, weight: 0.13200612879341714,
		init: [click('#run'), exists(row(1000, 1)), ...times(6, i => [click('#swaprows'), text(row(999, 1), i % 2 ? 999 : 2)])],
		run: '#swaprows', done: [text(row(999, 1), 2), text(row(2, 1), 999)], verify: [rows(1000), text(row(1, 1), 1), text(row(1000, 1), 1000)] },
	{ id: 'remove', jsfb: '06_remove-one-1k', title: 'remove a row', slowdown: 2, samples: 15, weight: 0.5277091212292658,
		init: [click('#run'), exists(row(1000, 1)), ...times(5, i => [text(row(9 - i, 1), 9 - i), click(icon(9 - i)), text(row(9 - i, 1), 10)]),
			text(row(5, 1), 10), text(row(4, 1), 4), text(row(6, 1), 11), click(icon(6)), text(row(6, 1), 12)],
		run: icon(4), done: [text(row(4, 1), 10)], verify: [rows(993), text(row(3, 1), 3), text(row(5, 1), 12)] },
	{ id: 'createMany', jsfb: '07_create10k', title: 'create 10,000 rows', slowdown: 1, samples: 15, weight: 0.5644449600965534,
		init: warm, run: '#runlots', done: [exists(label(10000))], verify: [rows(10000), text(row(1, 1), 5001), text(row(10000, 1), 15000)] },
	{ id: 'append', jsfb: '08_create1k-after1k_x2', title: 'append 1,000 to 1,000 rows', slowdown: 1, samples: 15, weight: 0.5508359820582848,
		init: [...warm, click('#run'), exists(row(1000, 1))], run: '#add', done: [exists(row(2000, 1))], verify: [rows(2000), text(row(1, 1), 5001), text(row(2000, 1), 7000)] },
	{ id: 'clear', jsfb: '09_clear1k_x8', title: 'clear 1,000 rows', slowdown: 4, samples: 15, weight: 0.4225836631419211,
		init: [...warm, click('#run'), text(row(1, 1), 5001)], run: '#clear', done: [missing(row(1000, 1))], verify: [rows(0)] },
]

// jsfb 21, 22 and 25, plus memory after five updates (jsfb 23 is defined but disabled there).
const memory = [
	{ id: 'ready-memory', jsfb: '21_ready-memory', title: 'ready memory', steps: [] },
	{ id: 'run-memory', jsfb: '22_run-memory', title: 'run memory', steps: [click('#run'), exists(label(1))] },
	{ id: 'update-memory', jsfb: '23_update5-memory', title: 'update 5x memory', steps: [click('#run'), exists(row(1000, 1)), ...times(5, i => [click('#update'), bangs(label(1), i + 1)])] },
	{ id: 'clear-memory', jsfb: '25_run-clear-memory', title: 'create/clear 5x memory', steps: times(5, i => [click('#run'), text(row(1000, 1), 1000 * (i + 1)), click('#clear'), missing(row(1000, 1))]) },
]

// jsfb 41, 42 and 43.
const startup = [
	{ id: 'size', jsfb: '41_size-uncompressed', title: 'uncompressed size (kB)' },
	{ id: 'brotli', jsfb: '42_size-compressed', title: 'brotli size (kB)' },
	{ id: 'paint', jsfb: '43_first-paint', title: 'first paint, brotli (ms)', scored: 3 },
]

const presets = {
	full: { frameworks: 'ajo,vanilla,crank,inferno,solid,preact', samples: null, memory: 3, startup: 5 },
	quick: { frameworks: 'ajo,vanilla,crank,inferno,solid,preact', samples: 5, memory: 1, startup: 3 },
	ajo: { frameworks: 'ajo,vanilla', samples: 5, memory: 1, startup: 3 },
	smoke: { frameworks: 'ajo,vanilla,crank,inferno,solid,preact', samples: 1, memory: 1, startup: 1 },
}
// A run without a preset but with --frameworks, --ops or --samples is custom: it saves only with --save.
const overrides = ['frameworks', 'ops', 'samples'].filter(key => arg[key] != null)
const named = ['ajo', 'quick', 'smoke'].find(name => arg[name])
const mode = named ?? (overrides.length ? 'custom' : 'full')
const preset = presets[named ?? 'full']
const title = mode + (overrides.length ? `: ${overrides.map(key => `--${key} ${arg[key]}`).join(' ')}` : '')
const ids = list(arg.frameworks ?? preset.frameworks)

// --baseline <ref>: Ajo at that git ref, built from the same subject source as the extra subject ajo@base.
if (arg.baseline) {
	if (arg.baseline === true || !ids.includes('ajo')) throw Error('--baseline takes a git ref and needs ajo among the frameworks')
	subjects['ajo@base'] = { ...subjects.ajo, ajo: base }
	if (!ids.includes('ajo@base')) ids.splice(ids.indexOf('ajo') + 1, 0, 'ajo@base')
}
const picked = arg.ops ? list(arg.ops) : null
const pick = (group, name) => group.filter(op => !picked || picked.includes(name) || picked.includes(op.id))
const ops = { cpu: pick(cpu, 'cpu'), memory: pick(memory, 'memory'), startup: pick(startup, 'startup') }
// Samples each operation takes per subject; a subject short of them gets no factor and the operation no score.
const expected = { cpu: op => arg.samples ? +arg.samples : preset.samples ?? op.samples, memory: () => preset.memory, startup: op => op.id == 'paint' ? preset.startup : 1 }

for (const id of ids) if (!subjects[id]) throw Error(`Unknown framework ${id}, expected one of ${Object.keys(subjects).join(', ')}`)
if (picked && !Object.values(ops).some(group => group.length)) throw Error(`No operation matches ${picked.join(', ')}`)

// Playwright closes its browsers on a signal but leaves the process running; stop the run too.
for (const signal of ['SIGINT', 'SIGTERM']) process.on(signal, () => setTimeout(() => process.exit(130), 200))

// Main: build, serve, verify every subject, then measure CPU round robin, memory and startup.
async function main() {
	await fs.rm(out, { recursive: true, force: true })
	await fs.mkdir(out, { recursive: true })
	const baseline = arg.baseline && await extract(arg.baseline)
	await Promise.all(ids.map(bundle))

	const server = await serve()
	const load = [os.loadavg()]
	const run = {
		date: new Date().toISOString(), mode, title, frameworks: ids, flags, headless: !arg.headed, baseline,
		ops: Object.fromEntries(Object.entries(ops).map(([name, group]) => [name, group.map(({ id, jsfb, slowdown, weight }) => ({ id, jsfb, slowdown, weight }))])),
		subjects: {}, cpu: {}, memory: {}, startup: {},
	}

	try {
		for (const id of ids) run.subjects[id] = { notes: await notes(id), size: await size(id) }

		await session(async browser => {
			run.chrome = browser.version()
			for (const id of ids) {
				const reason = await verify(browser, id)
				run.subjects[id].valid = !reason
				if (reason) run.subjects[id].reason = reason
				log(`verify ${id}: ${reason || 'ok'}`)
			}
		})

		const valid = ids.filter(id => run.subjects[id].valid)
		const entry = (group, id, op) => (run[group][id] ??= {})[op] ??= { values: [], errors: [], retries: [] }
		const record = async (target, fn) => {
			try {
				target.values.push(await fn())
			} catch (error) {
				target.errors.push(message(error))
			}
		}

		for (const op of ops.cpu) await session(async browser => {
			for (let i = 0; i < expected.cpu(op); i++) for (const id of order(valid, i)) await record(entry('cpu', id, op.id), async () => ({ round: i, ...await retry(() => sample(browser, id, op), entry('cpu', id, op.id).retries) }))
			log(`${op.id}: ${valid.map(id => `${id} ${fmt(stats(entry('cpu', id, op.id).values.map(v => v.total)).median)}`).join(', ')}`)
		})

		if (ops.memory.length) await session(async browser => {
			for (const op of ops.memory) for (let i = 0; i < expected.memory(op); i++) for (const id of order(valid, i)) await record(entry('memory', id, op.id), () => heap(browser, id, op))
		})

		for (const op of ops.startup) if (op.id != 'paint') for (const id of valid) entry('startup', id, op.id).values.push(run.subjects[id].size[op.id])
		if (ops.startup.some(op => op.id == 'paint')) await session(async browser => {
			brotli = true
			// One discarded load per subject: the first loads of a fresh browser pay its start-up work.
			for (const id of valid) await paint(browser, id).catch(() => {})
			for (let i = 0; i < preset.startup; i++) for (const id of order(valid, i)) await record(entry('startup', id, 'paint'), () => paint(browser, id))
			brotli = false
		})

		load.push(os.loadavg())
		run.load = load.map(values => values.map(v => +v.toFixed(2)))

		const body = report(run)
		console.log(`\n${body}`)
		const failed = ['cpu', 'memory', 'startup'].some(name => Object.values(run[name]).some(byOp => Object.values(byOp).some(entry => entry.errors.length)))
		if (arg.save || mode == 'full') await save(run, body, mode == 'full' && !arg.baseline && valid.length == ids.length && !failed)
	} finally {
		await new Promise(resolve => server.close(resolve))
	}
}

// Build

async function bundle(id) {
	const subject = subjects[id]
	const entry = path.join(dir, 'subjects', subject.entry)
	let input = { entryPoints: [entry] }

	if (subject.babel) {
		const { code } = await transformFileAsync(entry, { ...subject.babel, cwd: dir, babelrc: false, configFile: false })
		input = { stdin: { contents: code, resolveDir: path.dirname(entry), sourcefile: entry, loader: 'js' } }
	}

	await build({
		...input,
		outfile: path.join(out, `${id}.js`),
		bundle: true,
		format: 'esm',
		minify: true,
		target: 'chrome130',
		legalComments: 'none',
		define: { 'process.env.NODE_ENV': '"production"' },
		tsconfigRaw: {}, // the repository tsconfig sets Ajo's JSX; every subject declares its own
		jsx: subject.jsx,
		jsxFactory: subject.jsxFactory,
		jsxImportSource: subject.jsxImportSource,
		// Ajo resolves to the working tree, or to the extracted baseline for ajo@base.
		plugins: [{ name: 'ajo', setup: build => {
			build.onResolve({ filter: /^ajo\/jsx-runtime$/ }, () => ({ path: path.join(subject.ajo, 'jsx.js') }))
			build.onResolve({ filter: /^\.\.\/\.\.\/index\.js$/ }, () => ({ path: path.join(subject.ajo, 'index.js') }))
		} }],
		logLevel: 'warning',
	})
}

// Extracts the ajo package tree at ref into .dist/base; returns the ref and its commit for the report.
// Supports both monorepo commits (packages/ajo) and pre-monorepo commits (repo root).
async function extract(ref) {
	const git = (...args) => execFileSync('git', ['-C', root, ...args], { maxBuffer: 1 << 30 })
	const commit = git('rev-parse', '--verify', `${ref}^{commit}`).toString().trim()
	const toplevel = git('rev-parse', '--show-toplevel').toString().trim()
	let tree = commit
	try {
		execFileSync('git', ['-C', toplevel, 'cat-file', '-e', `${commit}:packages/ajo/index.js`], { stdio: 'ignore' })
		tree = `${commit}:packages/ajo`
	} catch {}

	// A fresh extraction, so files from an earlier ref never linger.
	await fs.rm(base, { recursive: true, force: true })
	await fs.mkdir(base, { recursive: true })
	execFileSync('tar', ['-x', '-C', base], { input: execFileSync('git', ['-C', toplevel, 'archive', tree], { maxBuffer: 1 << 30 }) })

	return { ref, commit }
}

function shell(id) {
	return `<!doctype html><html lang="en"><meta charset="utf-8"><title>${id}</title><link href="/css/bootstrap.min.css" rel="stylesheet"><link href="/main.css" rel="stylesheet"><div id="main"></div><script type="module" src="/${id}.js"></script>`
}

// Compresses each bundle once, before anything is timed; first paint serves the stored buffer.
async function size(id) {
	const file = path.join(out, `${id}.js`)
	const html = Buffer.from(shell(id)), js = await fs.readFile(file)
	const br = buffer => buffer.length >= 1024 ? zlib.brotliCompressSync(buffer) : buffer
	const kb = bytes => +(bytes / 1024).toFixed(1)

	if (js.length >= 1024) compressed.set(file, br(js))

	return { size: kb(html.length + js.length), brotli: kb(br(html).length + (compressed.get(file) ?? js).length) }
}

async function notes(id) {
	const source = await fs.readFile(path.join(dir, 'subjects', subjects[id].entry), 'utf8')

	return source.match(/^\/\/ jsfb notes: (.*)$/m)?.[1] ?? ''
}

// Serve: one page shell for every subject, cross origin isolated so memory can be measured.
// While first paint is measured, bundles of 1 KiB or more go out brotli compressed, as jsfb's server does for 43,
// from buffers compressed ahead of time by size(), so no sample waits on the compressor.
let brotli = false
const compressed = new Map()

function serve() {
	const types = { '.html': 'text/html', '.js': 'text/javascript', '.css': 'text/css', '.woff2': 'font/woff2', '.woff': 'font/woff', '.ttf': 'font/ttf', '.svg': 'image/svg+xml', '.eot': 'application/vnd.ms-fontobject' }
	const server = createServer(async (request, response) => {
		const { pathname } = new URL(request.url, 'http://localhost')
		const name = pathname.slice(1)
		const headers = { 'cross-origin-opener-policy': 'same-origin', 'cross-origin-embedder-policy': 'require-corp', 'cache-control': 'no-store' }
		const file = pathname == '/main.css' ? path.join(dir, 'main.css')
			: /^\/(css|fonts)\//.test(pathname) ? path.join(bootstrap, path.normalize(pathname))
			: name.endsWith('.js') && subjects[name.slice(0, -3)] ? path.join(out, name)
			: null

		try {
			let body = subjects[name] ? shell(name) : file ? await fs.readFile(file) : null
			if (brotli && compressed.has(file)) {
				body = compressed.get(file)
				headers['content-encoding'] = 'br'
			}
			response.writeHead(body ? 200 : pathname == '/favicon.ico' ? 204 : 404, { ...headers, 'content-type': file ? types[path.extname(file)] ?? 'text/plain' : 'text/html' })
			response.end(body ?? '')
		} catch {
			response.writeHead(404, headers)
			response.end()
		}
	})

	return new Promise((resolve, reject) => server.once('error', reject).listen(port, '127.0.0.1', () => resolve(server)))
}

// Browser

async function session(fn) {
	const browser = await chromium.launch({ ...executable(), headless: !arg.headed, args: flags })

	try {
		return await fn(browser)
	} finally {
		await browser.close()
	}
}

function executable() {
	if (process.env.PLAYWRIGHT_EXECUTABLE) return { executablePath: process.env.PLAYWRIGHT_EXECUTABLE }
	if (process.env.PLAYWRIGHT_CHANNEL === 'bundled') return {}
	return { channel: process.env.PLAYWRIGHT_CHANNEL ?? 'chrome' }
}

// A tab is a fresh page (Playwright gives each its own context, so its own renderer), its CDP session and its errors.
async function open(browser, id) {
	const page = await browser.newPage({ viewport })
	const tab = { page, cdp: await page.context().newCDPSession(page), errors: [] }

	page.on('pageerror', error => tab.errors.push(error.message))
	page.on('console', message => message.type() == 'error' && tab.errors.push(message.text()))
	try {
		await page.goto(`http://127.0.0.1:${port}/${id}`, { waitUntil: 'load' })
		await steps(tab, [exists('#run')])
		await evaluate(tab, 'document.fonts.ready.then(() => true)', true)
	} catch (error) {
		await page.close()
		throw Error([message(error), ...tab.errors].join('; '))
	}

	return tab
}

function clean(tab) {
	if (tab.errors.length) throw Error(tab.errors.join('; '))
}

async function evaluate(tab, expression, awaitPromise = false) {
	const { result, exceptionDetails } = await tab.cdp.send('Runtime.evaluate', { expression, returnByValue: true, awaitPromise })

	if (exceptionDetails) throw Error(exceptionDetails.exception?.description ?? exceptionDetails.text)

	return result.value
}

// One fixed expression per check list, so polling reuses the compiled script and never forces layout.
const checker = `(checks => checks.every(([type, selector, value]) => {
	if (type == 'count') return document.querySelectorAll(selector).length == value
	const el = document.querySelector(selector)
	if (type == 'missing') return !el
	if (!el) return false
	if (type == 'text') return el.textContent == value
	if (type == 'label') return new RegExp('^[a-z]+ [a-z]+ [a-z]+( !!!){' + value + '}$').test(el.textContent)
	if (type == 'class') return el.classList.contains(value)
	return true
}))`
const expr = checks => `${checker}(${JSON.stringify(checks)})`

async function poll(tab, checks) {
	const expression = expr(checks)
	const start = Date.now()

	while (!(await evaluate(tab, expression))) {
		if (Date.now() - start > timeout) throw Error(`timeout waiting for ${await describe(tab, checks)}`)
		await wait(10)
	}
}

async function assert(tab, checks) {
	if (!(await evaluate(tab, expr(checks)))) throw Error(`expected ${await describe(tab, checks)}`)
}

async function describe(tab, checks) {
	const found = await evaluate(tab, `${JSON.stringify(checks)}.map(([type, selector]) => type == 'count' ? document.querySelectorAll(selector).length : document.querySelector(selector)?.textContent ?? null)`)

	return checks.map(([type, selector, value], i) => `${type} ${selector}${value == null ? '' : ` ${JSON.stringify(value)}`} (found ${JSON.stringify(found[i])})`).join(', ')
}

async function point(tab, selector) {
	const found = await evaluate(tab, `(el => {
		if (!el) return null
		let r = el.getBoundingClientRect()
		if (r.top < 0 || r.bottom > innerHeight) { el.scrollIntoView({ block: 'center' }); r = el.getBoundingClientRect() }
		return [r.left + r.width / 2, r.top + r.height / 2]
	})(document.querySelector(${JSON.stringify(selector)}))`)

	if (!found) throw Error(`missing ${selector}`)

	return found
}

async function press(tab, selector) {
	const [x, y] = await point(tab, selector)
	await tab.page.mouse.click(x, y)
}

async function steps(tab, list) {
	for (const step of list) {
		if (step[0] == 'click') await press(tab, step[1])
		else await poll(tab, [step])
	}
}

// CPU sample, jsfb forkedBenchmarkRunnerPuppeteer: fresh page, untraced init, throttle, trace, GC, real click, commit.
async function sample(browser, id, op) {
	const tab = await open(browser, id)
	let tracing = false

	try {
		await steps(tab, op.init)
		await evaluate(tab, expr(op.done))
		const [x, y] = await point(tab, op.run)

		if (op.slowdown > 1) await tab.cdp.send('Emulation.setCPUThrottlingRate', { rate: op.slowdown })
		await browser.startTracing(tab.page, { categories })
		tracing = true
		await wait(50)
		await evaluate(tab, gc)
		await tab.page.mouse.click(x, y)
		await poll(tab, op.done)
		await wait(100)
		tracing = false
		const raw = await browser.stopTracing()
		await tab.cdp.send('Emulation.setCPUThrottlingRate', { rate: 1 })
		if (arg.traces) await keep(raw, `${id}_${op.id}_${Date.now()}.json`)
		await assert(tab, op.verify)
		clean(tab)

		return measure(JSON.parse(raw).traceEvents)
	} finally {
		if (tracing) await browser.stopTracing().catch(() => {})
		await tab.page.close()
	}
}

async function keep(raw, name) {
	const folder = path.join(dir, 'results', 'traces')

	await fs.mkdir(folder, { recursive: true })
	await fs.writeFile(path.join(folder, name), raw)
}

// Retries a rejected trace up to three attempts; every rejected attempt is recorded in retries.
async function retry(fn, retries, times = 3) {
	for (let i = 1; ; i++) try {
		return await fn()
	} catch (error) {
		if (i >= times || !error.retry) throw error
		retries.push(message(error))
	}
}

// Memory, jsfb runMemBenchmark: run the steps, forced GC, measureUserAgentSpecificMemory.
async function heap(browser, id, op) {
	const tab = await open(browser, id)

	try {
		if (!(await evaluate(tab, 'crossOriginIsolated'))) throw Error('page is not cross origin isolated')
		await steps(tab, op.steps)
		await evaluate(tab, gc)
		await wait(40)
		const bytes = await evaluate(tab, 'performance.measureUserAgentSpecificMemory().then(result => result.bytes)', true)
		clean(tab)

		return +(bytes / 1024 / 1024).toFixed(3)
	} finally {
		await tab.page.close()
	}
}

async function paint(browser, id) {
	const tab = await open(browser, id)

	try {
		const expression = "performance.getEntriesByType('paint').find(entry => entry.name == 'first-paint')?.startTime ?? null"
		const start = Date.now()
		let value

		while ((value = await evaluate(tab, expression)) == null && Date.now() - start < timeout) await wait(10)
		if (value == null) throw Error('no first-paint entry')

		return round(value)
	} finally {
		await tab.page.close()
	}
}

// Correctness, untimed, on a fresh page: jsfb isKeyed plus the semantics of every operation.
const probe = `window.__probe = {
	rows: () => [...document.querySelectorAll('tbody>tr')],
	trs: nodes => [...nodes].flatMap(n => n.nodeType != 1 ? [] : n.tagName == 'TR' ? [n] : [...n.querySelectorAll('tr')]),
	watch() {
		this.added = []
		this.removed = []
		this.observer ??= new MutationObserver(records => this.record(records))
		this.observer.observe(document.querySelector('table'), { childList: true, subtree: true })
	},
	record(records) {
		for (const r of records) this.added.push(...this.trs(r.addedNodes)), this.removed.push(...this.trs(r.removedNodes))
	},
	snap(target) {
		this.record(this.observer.takeRecords())
		this.added = []
		this.removed = []
		this.before = this.rows()
		this.labels = this.before.map(tr => tr.querySelector('a')?.textContent)
		this.target = target == null ? null : this.before[target]
	},
	check(kind) {
		this.record(this.observer.takeRecords())
		const now = this.rows(), was = this.before, removed = new Set(this.removed)
		const same = (a, b) => a.length == b.length && a.every((n, i) => n == b[i])
		const fresh = this.added.filter(n => !removed.has(n)).length
		const danger = now.filter(tr => tr.classList.contains('danger'))
		if (kind == 'swap') {
			const expected = was.slice()
			;[expected[1], expected[998]] = [expected[998], expected[1]]
			if (!same(now, expected)) return 'swap did not exchange the TRs of rows 2 and 999'
			if (!this.added.length || !this.removed.length || fresh) return 'swap must move TRs (removed ' + this.removed.length + ', added ' + this.added.length + ', new ' + fresh + ')'
		}
		if (kind == 'run') {
			if (now.length != 1000 || now.some(tr => was.includes(tr))) return 'run must replace every TR'
			if (this.added.length < 1000 || this.removed.length < was.length) return 'run added ' + this.added.length + ' and removed ' + this.removed.length + ' TRs'
			if (danger.length) return 'run must clear the selection'
		}
		if (kind == 'remove') {
			if (!same(now, was.filter(tr => tr != this.target))) return 'remove must remove exactly the clicked TR and keep the others'
			if (!removed.has(this.target)) return 'remove did not remove the stored TR'
		}
		if (kind == 'update') {
			if (!same(now, was)) return 'update replaced TRs'
			const wrong = now.findIndex((tr, i) => tr.querySelector('a').textContent != this.labels[i] + (i % 10 ? '' : ' !!!'))
			if (wrong >= 0) return 'update changed the wrong label at index ' + wrong
		}
		if (kind == 'select') {
			if (!same(now, was)) return 'select replaced TRs'
			if (danger.length != 1 || danger[0] != this.target) return 'select must mark exactly the clicked row'
		}
		if (kind == 'append' && (now.length != was.length + 1000 || !same(now.slice(0, was.length), was))) return 'append must keep the existing TRs and add 1,000'
		return ''
	},
	shape(el) {
		const attrs = [...el.attributes].filter(a => !(a.name == 'class' && !a.value)).map(a => a.name == 'class' ? '.' + a.value.trim().split(/\\s+/).sort().join('.') : '[' + a.name + '=' + a.value + ']').sort()
		return el.localName + attrs.join('') + '(' + [...el.children].map(child => this.shape(child)).join(',') + ')'
	},
}`
const rowShape = 'tr(td.col-md-1(),td.col-md-4(a()),td.col-md-1(a(span.glyphicon.glyphicon-remove[aria-hidden=true]())),td.col-md-6())'
const buttons = [['run', 'Create 1,000 rows'], ['runlots', 'Create 10,000 rows'], ['add', 'Append 1,000 rows'], ['update', 'Update every 10th row'], ['clear', 'Clear'], ['swaprows', 'Swap Rows']]

async function verify(browser, id) {
	let tab

	try {
		tab = await open(browser, id)
		const markup = await evaluate(tab, `[
			!!document.querySelector('#main>.container>.jumbotron'),
			${JSON.stringify(buttons)}.every(([id, text]) => document.getElementById(id)?.matches('button.btn.btn-primary.btn-block[type=button]') && document.getElementById(id).textContent.trim() == text),
			!!document.querySelector('#main>.container>table.table.table-hover.table-striped.test-data>tbody'),
			!!document.querySelector('#main>.container>span.preloadicon.glyphicon.glyphicon-remove[aria-hidden=true]'),
		].every(Boolean)`)
		if (!markup) throw Error('page markup differs from jsfb (container, jumbotron buttons, table or preload icon)')

		// Each act clicks for real, waits for the jsfb end state, then checks node identity and mutations.
		const act = async (selector, done, kind, target) => {
			await evaluate(tab, `__probe.snap(${target ?? null})`)
			await press(tab, selector)
			await poll(tab, done)
			const reason = kind && await evaluate(tab, `__probe.check(${JSON.stringify(kind)})`)
			if (reason) throw Error(reason)
		}

		await press(tab, '#add')
		await poll(tab, [text(row(1000, 1), 1000)])
		await assert(tab, [rows(1000), text(row(1, 1), 1), bangs(label(1000), 0)])
		const shape = await evaluate(tab, `(${probe}, __probe.shape(document.querySelector(${JSON.stringify(row(1000))})))`)
		if (shape != rowShape) throw Error(`row markup ${shape}, expected ${rowShape}`)
		await evaluate(tab, '__probe.watch()')

		await act('#swaprows', [text(row(2, 1), 999), text(row(999, 1), 2)], 'swap')
		await act('#run', [text(row(1000, 1), 2000)], 'run')
		await act(icon(2), [text(row(2, 1), 1003)], 'remove', 1)
		await act('#update', [bangs(label(991), 1)], 'update')
		await act(label(5), [has(row(5), 'danger')], 'select', 4)
		await act(label(2), [has(row(2), 'danger')], 'select', 1)
		await act('#add', [rows(1999)], 'append')
		await act('#clear', [rows(0)])
		await act('#runlots', [exists(label(10000))])
		await assert(tab, [rows(10000)])
		clean(tab)

		return ''
	} catch (error) {
		return message(error)
	} finally {
		await tab?.page.close()
	}
}

// Trace, port of jsfb webdriver-ts/src/timeline.ts: computeResultsCPU, computeResultsJS, computeResultsPaint.
const kinds = { Layout: 'layout', FunctionCall: 'functioncall', HitTest: 'hittest', Commit: 'commit', Paint: 'paint', FireAnimationFrame: 'fireAnimationFrame' }
const scriptNames = ['EventDispatch', 'EvaluateScript', 'v8.evaluateModule', 'FunctionCall', 'TimerFire', 'FireIdleCallback', 'FireAnimationFrame', 'RunMicrotasks', 'V8.Execute']
const paintNames = ['UpdateLayoutTree', 'Layout', 'Commit', 'Paint', 'Layerize', 'PrePaint']

function measure(trace) {
	const events = []
	const push = (type, e, dur = +e.dur) => events.push({ type, ts: +e.ts, dur, end: +e.ts + dur, pid: e.pid })

	for (const e of trace) {
		if (e.name == 'EventDispatch') {
			const type = e.args?.data?.type
			if (type == 'click' || type == 'mousedown' || type == 'pointerup') push(type, e)
		} else if (kinds[e.name] && e.ph == 'X') push(kinds[e.name], e)
		else if (e.name == 'TimerFire' && e.ph == 'X') push('timerFire', e, 0)
		else if (e.name == 'RequestAnimationFrame') push('requestAnimationFrame', e, 0)
	}

	events.sort((a, b) => a.end - b.end)

	const clicks = events.filter(e => e.type == 'click')
	const fail = reason => Object.assign(Error(reason), { retry: true })

	if (events.filter(e => e.type == 'mousedown').length > 1) throw fail('more than one mousedown in the trace')
	if (clicks.length != 1) throw fail(`expected exactly one click in the trace, found ${clicks.length}`)

	const [click] = clicks
	const main = events.filter(e => (e.ts > click.end || e == click) && e.pid == click.pid)
	const from = main.filter(e => ['click', 'fireAnimationFrame', 'timerFire', 'layout', 'functioncall'].includes(e.type)).at(-1)
	const commits = main.filter(e => e.type == 'commit')
	const commit = commits.find(e => e.ts > from.end) ?? commits.at(-1)

	if (!commit) throw fail('no commit after the click')

	// Polling through CDP runs as EvaluateScript; one between the click and the commit would put harness time in the window.
	const polls = trace.filter(e => e.name == 'EvaluateScript' && e.ph == 'X' && e.pid == click.pid && +e.ts > click.end && +e.ts < commit.ts).length
	if (polls) throw fail(`${polls} harness poll(s) between the click and the commit`)

	const layouts = main.filter(e => e.type == 'layout')
	const rafs = events.filter(e => e.type == 'requestAnimationFrame' && e.ts >= click.ts && e.ts <= click.end)
	const fafs = events.filter(e => e.type == 'fireAnimationFrame' && e.ts >= click.ts && e.ts < commit.ts)
	let total = (commit.end - click.ts) / 1000
	let rafDelay = 0

	if (rafs.length && fafs.length) {
		const delay = (fafs[0].ts - click.end) / 1000
		if (rafs.length == 1 && fafs.length == 1) {
			if (delay > 16 && !layouts.some(e => e.ts < fafs[0].ts)) total -= rafDelay = delay - 16
		} else if (fafs.length == 1) throw Error('one FireAnimationFrame with inconsistent RequestAnimationFrame events')
	}

	if (!(total > 0)) throw Error(`duration ${total} is not positive`)

	// jsfb extractRelevantTraceEvents: of the EventDispatch events only the click counts, and only as script.
	const within = (names, withClick) => trace
		.filter(e => e.ph == 'X' && e.pid == click.pid && +e.ts >= click.ts && +e.ts <= commit.end)
		.filter(e => e.name == 'EventDispatch' ? withClick && e.args?.data?.type == 'click' : names.includes(e.name))
		.map(e => ({ start: +e.ts, end: +e.ts + +e.dur }))

	return {
		total: round(total),
		script: round(union(within(scriptNames, true)) / 1000),
		paint: round(union(within(paintNames, false)) / 1000),
		commits: commits.length,
		maxDelta: round((commits.at(-1).ts - commits[0].ts) / 1000),
		layouts: layouts.length,
		rafDelay: round(rafDelay),
	}
}

// Covered time of the intervals, by a sorted merge. jsfb's newContainedInterval drops both of two
// identical intervals and counts partial overlaps twice; on nested main thread events both agree.
function union(intervals) {
	let sum = 0, end = -Infinity

	for (const iv of intervals.toSorted((a, b) => a.start - b.start)) if (iv.end > end) {
		sum += iv.end - Math.max(iv.start, end)
		end = iv.end
	}

	return sum
}

// Statistics and report, jsfb webdriver-ts-results/src/Common.ts.

function stats(values) {
	const n = values.length
	if (!n) return { n, min: NaN, max: NaN, mean: NaN, median: NaN, sd: NaN, ci: NaN }
	const sorted = values.toSorted((a, b) => a - b)
	const mean = values.reduce((a, b) => a + b, 0) / n
	const sd = n > 1 ? Math.sqrt(values.reduce((sum, v) => sum + (v - mean) ** 2, 0) / (n - 1)) : 0
	const median = n % 2 ? sorted[n >> 1] : (sorted[n / 2 - 1] + sorted[n / 2]) / 2

	return { n, min: sorted[0], max: sorted[n - 1], mean, median, sd, ci: n > 1 ? quantile(n - 1) * sd / Math.sqrt(n) : NaN }
}

// Two sided 95% quantile of Student's t (2.776 at n = 5, 2.145 at n = 15), by bisection on pvalue.
function quantile(df) {
	let lo = 0, hi = 64

	for (let i = 0; i < 60; i++) {
		const mid = (lo + hi) / 2
		if (pvalue(mid, df) > 0.05) lo = mid
		else hi = mid
	}

	return hi
}

function summarize(results, group, key = v => v) {
	const table = {}

	for (const [id, byOp] of Object.entries(results)) for (const op of group) {
		const entry = byOp[op.id]
		if (entry) (table[op.id] ??= {})[id] = stats(entry.values.map(key))
	}

	return table
}

// Median over the base's median (the fastest complete subject by default), for complete cells only.
function factors(table, group, ids, want, base) {
	const out = {}
	const done = (op, id) => table[op.id]?.[id]?.n >= want(op)

	for (const op of group) {
		const ref = base ? (done(op, base) ? table[op.id][base].median : NaN) : Math.min(...ids.filter(id => done(op, id)).map(id => table[op.id][id].median))
		for (const id of ids) (out[id] ??= {})[op.id] = done(op, id) ? table[op.id][id].median / ref : NaN
	}

	return out
}

// The operations that enter scores: every subject complete, with at least op.scored samples where set.
function scoring(table, group, ids, want) {
	const scored = group.filter(op => want(op) >= (op.scored ?? 1) && ids.every(id => table[op.id]?.[id]?.n >= want(op)))
	const left = group.filter(op => !scored.includes(op)).map(op => `${op.id} (${want(op) < (op.scored ?? 1) ? `fewer than ${op.scored} samples` : `a subject below ${want(op)} samples`})`)

	return { scored, note: left.length ? [`Left out of the score: ${left.join(', ')}.`, ''] : [] }
}

function score(byOp, group, weighted) {
	let sum = 0, weights = 0

	for (const op of group) {
		const value = byOp?.[op.id]
		if (!Number.isFinite(value)) return NaN
		const weight = weighted ? op.weight : 1
		sum += weight * Math.log(value)
		weights += weight
	}

	return weights ? Math.exp(sum / weights) : NaN
}

function report(run) {
	const ids = run.frameworks.filter(id => run.subjects[id].valid)
	const lines = [
		`# Ajo bench (${run.title ?? run.mode})`,
		'',
		`- date: ${run.date}`,
		`- chrome: ${run.chrome}, ${run.headless ? 'headless' : 'headed'}, ${viewport.width}x${viewport.height}`,
		`- load average (1, 5, 15 min): start ${run.load[0].join(' ')}, end ${run.load.at(-1).join(' ')}`,
		`- cpu samples: ${ops.cpu.map(op => `${op.id} ${expected.cpu(op)}`).join(', ') || 'none'}`,
		...run.baseline ? [`- baseline: ajo@base is Ajo at ${run.baseline.ref} (${run.baseline.commit.slice(0, 12)}), built from the same subject source`] : [],
		'',
	]
	const invalid = run.frameworks.filter(id => !run.subjects[id].valid)

	if (invalid.length) lines.push('## Invalid subjects (excluded)', '', ...invalid.map(id => `- ${id}: ${run.subjects[id].reason}`), '')

	if (ops.cpu.length && ids.length) {
		const totals = summarize(run.cpu, ops.cpu, v => v.total)
		const script = summarize(run.cpu, ops.cpu, v => v.script)
		const paints = summarize(run.cpu, ops.cpu, v => v.paint)
		const factor = factors(totals, ops.cpu, ids, expected.cpu)
		const vanilla = ids.includes('vanilla') && factors(totals, ops.cpu, ids, expected.cpu, 'vanilla')
		const { scored, note } = scoring(totals, ops.cpu, ids, expected.cpu)

		lines.push('## CPU: total ms, median (mean ± half width of its 95% CI, Student t), factor to the fastest', '', table(['operation', ...ids], [
			...ops.cpu.map(op => [`${op.id} (${op.title}${op.slowdown > 1 ? `, ${op.slowdown}x slowdown` : ''})`, ...ids.map(id => cell(totals[op.id]?.[id], factor[id][op.id], expected.cpu(op)))]),
			['weighted geometric mean', ...ids.map(id => fmt(score(factor[id], scored, true)))],
		]), '', ...note)
		if (vanilla) lines.push('## CPU: ratio to vanilla (median / vanilla median)', '', table(['operation', ...ids], [
			...ops.cpu.map(op => [op.id, ...ids.map(id => fmt(vanilla[id][op.id]))]),
			['weighted geometric mean', ...ids.map(id => fmt(score(vanilla[id], scored, true)))],
		]), '')
		lines.push('## CPU: script / paint ms (medians)', '', table(['operation', ...ids], ops.cpu.map(op => [op.id, ...ids.map(id => `${fmt(script[op.id]?.[id]?.median, 1)} / ${fmt(paints[op.id]?.[id]?.median, 1)}`)])), '')
		if (run.baseline && ids.includes('ajo') && ids.includes('ajo@base')) lines.push(...ab(run))
	}

	for (const [name, group, heading] of [['memory', ops.memory, 'Memory: MB, median (factor)'], ['startup', ops.startup, 'Startup: median (factor)']]) {
		if (!group.length || !ids.length) continue
		const want = expected[name]
		const summary = summarize(run[name], group)
		const factor = factors(summary, group, ids, want)
		const { scored, note } = scoring(summary, group, ids, want)
		lines.push(`## ${heading}`, '', table(['metric', ...ids], [
			...group.map(op => [op.title + (scored.includes(op) ? '' : ', not scored'), ...ids.map(id => `${fmt(summary[op.id]?.[id]?.median)} (${fmt(factor[id][op.id])})${short(summary[op.id]?.[id], want(op))}`)]),
			['geometric mean', ...ids.map(id => fmt(score(factor[id], scored, false)))],
		]), '', ...note)
	}

	const flagsFound = plausibility(run, ids)
	if (flagsFound.length) lines.push('## Plausibility', '', ...flagsFound, '')

	const errors = []
	for (const name of ['cpu', 'memory', 'startup']) for (const id of ids) for (const [op, entry] of Object.entries(run[name][id] ?? {})) {
		for (const error of new Set(entry.errors)) errors.push(`- ${name} ${op} ${id}: ${error.replace(/\s+/g, ' ')}${entry.errors.length > 1 ? ` (${entry.errors.filter(e => e == error).length}x)` : ''}`)
	}
	if (errors.length) lines.push('## Failed samples (not averaged)', '', ...errors, '')

	lines.push('## Subject notes (jsfb #772 manual DOM, #796 rAF, #800 per-row selection, #801 delegation)', '', ...run.frameworks.map(id => `- ${id}: ${run.subjects[id].notes || '-'}`), '')
	lines.push('Vanilla writes the jsfb static markup at module evaluation (jsfb keeps it in index.html), so its first paint is not comparable with jsfb. Sizes come from one shared esbuild config.', '')

	return lines.join('\n')
}

function plausibility(run, ids) {
	const lines = []

	for (const id of ids) for (const op of ops.cpu) {
		const values = run.cpu[id]?.[op.id]?.values ?? []
		const layouts = values.filter(v => v.layouts > 0).length
		const commits = values.filter(v => v.commits > 1).length
		const rafs = values.filter(v => v.rafDelay > 0).length
		const retries = run.cpu[id]?.[op.id]?.retries ?? []
		if (op.id == 'select' && layouts) lines.push(`- select ${id}: layout during select in ${layouts}/${values.length} samples`)
		if (commits) lines.push(`- ${op.id} ${id}: more than one commit in ${commits}/${values.length} samples (max delta ${fmt(Math.max(...values.map(v => v.maxDelta)), 1)} ms)`)
		if (rafs) lines.push(`- ${op.id} ${id}: rAF delay correction applied in ${rafs}/${values.length} samples`)
		if (retries.length) lines.push(`- ${op.id} ${id}: ${retries.length} rejected attempt(s) retried: ${[...new Set(retries)].join('; ')}`)
	}

	return lines
}

function cell(s, factor, want) {
	return (s?.n ? `${fmt(s.median, 1)} (${fmt(s.mean, 1)} ± ${fmt(s.ci, 1)}), ${fmt(factor)}` : '-') + short(s, want)
}

// Marks a cell with fewer samples than the operation takes, as n/expected.
function short(s, want) {
	return (s?.n ?? 0) < want ? ` n ${s?.n ?? 0}/${want}` : ''
}

function table(head, body) {
	const line = cells => `| ${cells.join(' | ')} |`

	return [line(head), line(head.map((_, i) => i ? '---:' : '---')), ...body.map(line)].join('\n')
}

// In-run A/B: ajo against ajo@base, paired by round. The two run seconds apart in every round, in
// alternating order, so for identical code log(ajo / ajo@base) centers on 0 whatever load the round
// had; a one sample t-test on those logs per operation gives the verdict. The script column is the
// median per round script ratio, information only.
function ab(run) {
	const rows = []
	let tests = 0

	for (const op of ops.cpu) {
		const base = new Map((run.cpu['ajo@base']?.[op.id]?.values ?? []).map(v => [v.round, v]))
		const pairs = (run.cpu.ajo?.[op.id]?.values ?? []).flatMap(v => base.has(v.round) ? [[v, base.get(v.round)]] : [])
		const s = stats(pairs.map(([a, b]) => Math.log(a.total / b.total)))
		const p = s.n < 2 ? NaN : s.sd ? pvalue(s.mean / (s.sd / Math.sqrt(s.n)), s.n - 1) : s.mean ? 0 : 1
		const script = stats(pairs.map(([a, b]) => a.script / b.script)).median

		if (s.n >= 2) tests++
		rows.push([op.id, s.n, fmt(Math.exp(s.mean), 3), s.n < 2 ? '-' : `${fmt(Math.exp(s.mean - s.ci), 3)} to ${fmt(Math.exp(s.mean + s.ci), 3)}`, fmt(p, 3), p <= 0.05 ? (s.mean < 0 ? 'faster' : 'slower') : '-', fmt(script, 3)])
	}

	return [
		`## CPU: ajo / ajo@base, paired by round (geometric mean of total ratios, 95% CI, paired t-test on the logs)`, '',
		table(['operation', 'pairs', 'ajo / base', '95% CI', 'p', 'verdict', 'script ratio'], rows), '',
		tests ? `Verdicts at p <= 0.05, one test per operation with no correction: identical code gets about ${fmt(tests * 0.05, 2)} false verdicts per run.` : 'No operation has 2 pairs: no verdicts.', '',
	]
}

// Two sided p value of Student's t: I_{df/(df+t^2)}(df/2, 1/2).
function pvalue(t, df) {
	return beta(df / (df + t * t), df / 2, 0.5)
}

function beta(x, a, b) {
	if (x <= 0) return 0
	if (x >= 1) return 1
	const front = Math.exp(lgamma(a + b) - lgamma(a) - lgamma(b) + a * Math.log(x) + b * Math.log(1 - x))

	return x < (a + 1) / (a + b + 2) ? front * fraction(x, a, b) / a : 1 - front * fraction(1 - x, b, a) / b
}

function fraction(x, a, b) {
	let c = 1, d = 1 - (a + b) * x / (a + 1), h

	d = 1 / (Math.abs(d) < 1e-30 ? 1e-30 : d)
	h = d
	for (let m = 1; m <= 200; m++) {
		for (const num of [m * (b - m) * x / ((a + 2 * m - 1) * (a + 2 * m)), -(a + m) * (a + b + m) * x / ((a + 2 * m) * (a + 2 * m + 1))]) {
			d = 1 + num * d
			d = 1 / (Math.abs(d) < 1e-30 ? 1e-30 : d)
			c = 1 + num / c
			if (Math.abs(c) < 1e-30) c = 1e-30
			h *= d * c
		}
		if (Math.abs(d * c - 1) < 1e-12) break
	}

	return h
}

function lgamma(z) {
	const g = [676.5203681218851, -1259.1392167224028, 771.32342877765313, -176.61502916214059, 12.507343278686905, -0.13857109526572012, 9.9843695780195716e-6, 1.5056327351493116e-7]
	if (z < 0.5) return Math.log(Math.PI / Math.abs(Math.sin(Math.PI * z))) - lgamma(1 - z)
	z -= 1
	let x = 0.99999999999980993
	for (let i = 0; i < g.length; i++) x += g[i] / (z + i + 1)
	const t = z + g.length - 0.5

	return 0.5 * Math.log(2 * Math.PI) + (z + 0.5) * Math.log(t) - t + Math.log(x)
}

async function save(run, body, latest) {
	const folder = path.join(dir, 'results')
	const file = path.join(folder, run.date.replace(/[:.]/g, '-'))

	await fs.mkdir(folder, { recursive: true })
	await fs.writeFile(`${file}.json`, JSON.stringify(run, null, '\t'))
	await fs.writeFile(`${file}.md`, body)
	if (latest) await fs.writeFile(path.join(folder, 'latest.md'), body)
	console.log(`wrote ${path.relative(process.cwd(), file)}.json and .md${latest ? ', and latest.md' : ''}`)
}

// Helpers

// Round i runs the subjects rotated by i, with ajo and ajo@base alternating which of the two goes first.
function order(values, i) {
	const k = i % values.length
	const out = [...values.slice(k), ...values.slice(0, k)], a = out.indexOf('ajo'), b = out.indexOf('ajo@base')

	if (a >= 0 && b >= 0 && a < b == !!(i % 2)) [out[a], out[b]] = [out[b], out[a]]

	return out
}

function round(value) {
	return Math.round(value * 10) / 10
}

function fmt(value, digits = 2) {
	return Number.isFinite(value) ? value.toFixed(digits) : '-'
}

function message(error) {
	return String(error?.message ?? error).split('\n')[0]
}

function log(line) {
	console.error(line)
}

function wait(ms) {
	return new Promise(resolve => setTimeout(resolve, ms))
}

function list(value) {
	return String(value).split(/[,\s]+/).filter(Boolean)
}

function args(values) {
	const out = {}

	for (let i = 0; i < values.length; i++) if (values[i].startsWith('--')) {
		const [key, value] = values[i].slice(2).split('=')
		out[key] = value ?? (values[i + 1]?.startsWith('--') || values[i + 1] == null ? true : values[++i])
	}

	return out
}

await main()
