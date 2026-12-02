import { execFile } from 'node:child_process'
import { mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, symlinkSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { afterAll, beforeAll, describe, expect, it } from 'vitest'

// Every command of a project with this plugin, run through the kit entry an
// App runs, with --json and one expected failure each: stdout is exactly one
// JSON document with the command's code and next step.

const plugin = fileURLToPath(new URL('..', import.meta.url))
const manifest = JSON.parse(readFileSync(join(plugin, 'package.json'), 'utf8'))
const kit = realpathSync(join(plugin, 'node_modules', 'ajo-kit'))
const installed = JSON.parse(readFileSync(join(kit, 'package.json'), 'utf8'))
const entry = join(kit, installed.bin.kit)
const runner = entry.endsWith('.ts') ? join(plugin, '..', '..', 'node_modules', '.bin', 'tsx') : process.execPath
// A kit older than the peer range has another runner, which cannot load this
// plugin: the table runs once the devDependency is a kit the range allows.
const older = installed.version.localeCompare(manifest.peerDependencies['ajo-kit'].replace(/^\^/, ''), 'en', { numeric: true }) < 0

const outside = 'Run kit in a project directory whose package.json depends on ajo-kit'
const unnamed = 'Add "kit": { "host": "apps.example.com" } to package.json, with the name of your host'

/** One expected failure per command, by usage; `project` runs it in the App, else in an empty directory. */
const table: Record<string, { argv: string[]; project?: true; code: string; next: string }> = {
	'dev': { argv: ['dev', '--port', 'none'], project: true, code: 'usage', next: 'pnpm kit dev --port 5173' },
	'build': { argv: ['build'], code: 'not_a_project', next: outside },
	'migrate up': { argv: ['migrate', 'up'], code: 'not_a_project', next: outside },
	'migrate down': { argv: ['migrate', 'down'], code: 'not_a_project', next: outside },
	'migrate status': { argv: ['migrate', 'status'], code: 'not_a_project', next: outside },
	'migrate create <name>': { argv: ['migrate', 'create'], project: true, code: 'usage', next: 'pnpm kit migrate create --help' },
	'seed': { argv: ['seed'], code: 'not_a_project', next: outside },
	'deploy': { argv: ['deploy'], project: true, code: 'host_unknown', next: unnamed },
	'host create': { argv: ['host', 'create', '--name', 'notes.localhost'], project: true, code: 'provider_unknown', next: 'pnpm kit host create --provider local --name notes.localhost' },
	'host update': { argv: ['host', 'update'], project: true, code: 'host_unknown', next: unnamed },
	'host delete <host>': { argv: ['host', 'delete', 'notes.localhost'], project: true, code: 'host_unknown', next: 'Name a host kit host create made' },
}

let root: string
let app: string
let empty: string

/** Runs the kit entry in `cwd` with a private configuration directory. */
const run = (argv: string[], cwd: string) => new Promise<{ status: number; stdout: string; stderr: string }>(done => {
	const env = { ...process.env, XDG_CONFIG_HOME: join(root, 'config'), XDG_CACHE_HOME: join(root, 'cache'), NO_COLOR: '1' }
	execFile(runner, [entry, ...argv], { cwd, env, encoding: 'utf8' },
		(error, stdout, stderr) => done({ status: error ? Number(error.code) : 0, stdout, stderr }))
})

beforeAll(() => {
	root = mkdtempSync(join(tmpdir(), 'ajo-commands-'))
	app = join(root, 'notes')
	empty = join(root, 'empty')
	mkdirSync(join(app, 'node_modules'), { recursive: true })
	mkdirSync(empty)
	writeFileSync(join(app, 'package.json'), JSON.stringify({
		name: 'notes',
		dependencies: { 'ajo-kit': installed.version },
		devDependencies: { 'ajo-kit-server': manifest.version },
	}))
	symlinkSync(kit, join(app, 'node_modules', 'ajo-kit'))
	symlinkSync(plugin, join(app, 'node_modules', 'ajo-kit-server'))
})
afterAll(() => rmSync(root, { recursive: true, force: true }))

describe.skipIf(older)(`the kit entry of ajo-kit ${installed.version}`, () => {
	it('lists exactly the commands of the table', async () => {
		const { status, stdout } = await run(['--help'], app)
		expect(status).toBe(0)
		const lines = stdout.split('\n')
		const start = lines.indexOf('Commands:') + 1
		const usages = lines.slice(start, lines.indexOf('', start)).map(line => line.slice(2).split(/ {2,}/)[0])
		expect(usages.sort()).toEqual(Object.keys(table).sort())
	}, 30_000)

	it.concurrent.each(Object.entries(table))('%s fails with one JSON document, its code and next step', async (_, { argv, project, code, next }) => {
		const { status, stdout, stderr } = await run([...argv, '--json'], project ? app : empty)
		expect(status).toBe(1)
		expect(stdout.endsWith('\n') && !stdout.slice(0, -1).includes('\n')).toBe(true)
		const document = JSON.parse(stdout)
		expect(document).toEqual({ ok: false, error: { code, message: expect.any(String) }, next })
		expect(stderr).toContain(`✗ ${document.error.message}\nnext: ${next}\n`)
	}, 30_000)
})
