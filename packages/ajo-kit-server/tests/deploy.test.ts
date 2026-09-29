import { EventEmitter } from 'node:events'
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, statSync, symlinkSync, writeFileSync } from 'node:fs'
import * as childProcess from 'node:child_process'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { PassThrough } from 'node:stream'
import { fileURLToPath } from 'node:url'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import * as upload from '../src/upload.ts'
import { currentBranch, environmentOf, project, register, script } from '../src/commands.ts'
import * as ca from '../src/host/ca.ts'
import { archive } from '../src/image.ts'
import { served } from './served.ts'

vi.mock('node:child_process', async importOriginal => {
	const original = await importOriginal<typeof import('node:child_process')>()
	return { ...original, spawn: vi.fn() }
})
vi.mock('../src/upload.ts', { spy: true })

const git = (dir: string, ...args: string[]) => {
	const result = childProcess.spawnSync('git', args, { cwd: dir, encoding: 'utf8' })
	if (result.status !== 0) throw new Error(result.stderr)
}

/** A child process that prints these lines, then closes with this status. */
function child(stdout: string[], stderr: string[] = [], status = 0) {
	const process = Object.assign(new EventEmitter(), { stdout: new PassThrough(), stderr: new PassThrough() })
	const ended = Promise.all([process.stdout, process.stderr].map(stream => new Promise(done => stream.once('end', done))))
	setImmediate(() => {
		process.stdout.end(stdout.map(line => line + '\n').join(''))
		process.stderr.end(stderr.map(line => line + '\n').join(''))
	})
	ended.then(() => setImmediate(() => process.emit('close', status)))
	return process
}
/** kit build --json: its document on stdout, its human lines and its tools' on stderr. */
const built = (document: object = { ok: true, result: { staged: '.ajo', sealed: true, artifact: 'dist/ajo' }, next: null }, stderr: string[] = []) =>
	child([JSON.stringify(document)], stderr)

let root: string
let dir: string
let hosts: string
let reports: string[]

beforeEach(() => {
	root = mkdtempSync(join(tmpdir(), 'ajo-command-'))
	dir = join(root, 'blog')
	hosts = join(root, 'config', 'ajo', 'hosts')
	reports = []
	const files: Record<string, string> = {
		'package.json': JSON.stringify({ name: '@acme/blog', kit: { host: 'gp.test' } }),
		'node_modules/ajo-engine/bin/ajo-engine': 'engine',
		'node_modules/ajo-engine/LICENSE': 'license',
		'node_modules/ajo-engine/THIRD_PARTY.md': 'third party',
		'node_modules/ajo-engine/licenses/quickjs-MIT.txt': 'quickjs',
		'dist/ajo/manifest.json': JSON.stringify({ capabilities: [], fs: { roots: ['/ajo/data'] } }),
	}
	for (const [path, text] of Object.entries(files)) {
		mkdirSync(dirname(join(dir, path)), { recursive: true })
		writeFileSync(join(dir, path), text)
	}
	git(dir, 'init', '-q', '-b', 'main')
	mkdirSync(join(hosts, 'gp.test'), { recursive: true })
	vi.spyOn(process, 'cwd').mockReturnValue(dir)
	vi.stubEnv('XDG_CONFIG_HOME', join(root, 'config'))
})
afterEach(() => {
	vi.restoreAllMocks()
	vi.unstubAllEnvs()
	vi.mocked(childProcess.spawn).mockReset()
	vi.mocked(upload.uploader).mockReset()
	rmSync(root, { recursive: true, force: true })
})

/** Runs `kit deploy` as the kit runner does: through the registered action. */
async function deploy(options: { resume?: string } = {}) {
	const commands: Record<string, any> = {}
	register({ command: (usage: string, command: unknown) => { commands[usage] = command } })
	return commands.deploy.action({ args: [], options, report: (line: string) => reports.push(line) })
}

/** Records SSH access for gp.test: a forwarded loopback port and a key outside the project. */
function access(ssh: object = {}) {
	const identity = join(root, 'id_ed25519')
	writeFileSync(identity, 'key', { mode: 0o600 })
	writeFileSync(join(hosts, 'gp.test', 'host.json'), JSON.stringify({ provider: 'local', ssh: { address: '127.0.0.1', port: 2222, identity, ...ssh } }), { mode: 0o600 })
	writeFileSync(join(hosts, 'gp.test', 'known_hosts'), '[127.0.0.1]:2222 ssh-ed25519 AAAA\n', { mode: 0o644 })
	return identity
}

/** Answers kit build, then deploy.sh with these lines; returns what deploy.sh received. */
function host(stdout: string[], stderr: string[] = [], status = 0) {
	const sent: { args: string[]; mode: number; bytes: Buffer }[] = []
	vi.mocked(childProcess.spawn).mockImplementation(((command: string, args: string[]) => {
		if (command === process.execPath) return built()
		sent.push({ args, mode: statSync(args[1]).mode & 0o777, bytes: readFileSync(args[1]) })
		return child(stdout, stderr, status)
	}) as any)
	return sent
}

function token(app = 'blog') {
	const file = join(hosts, 'gp.test', 'tokens', app)
	mkdirSync(dirname(file), { recursive: true })
	writeFileSync(file, 'synthetic-command-token-private', { mode: 0o600 })
	return file
}

describe('register', () => {
	it('adds a deploy command whose only option is --resume, a string', () => {
		const commands: Record<string, any> = {}
		register({ command: (usage: string, command: unknown) => { commands[usage] = command } })
		expect(commands.deploy.options).toEqual({ resume: { type: 'string', describe: expect.any(String) } })
		expect(typeof commands.deploy.action).toBe('function')
	})
})

describe('project', () => {
	it('drops the npm scope from the App name and reads kit.host', () => {
		expect(project()).toEqual({ app: 'blog', host: 'gp.test' })
	})
	it.each(['Bad Name', '1app', 'app-', 'a'.repeat(33), 'app.demo', '@acme/'])('refuses App name %j with name_invalid', name => {
		writeFileSync(join(dir, 'package.json'), JSON.stringify({ name, kit: { host: 'gp.test' } }))
		expect(() => project()).toThrow(expect.objectContaining({ code: 'name_invalid', next: expect.stringContaining('package.json#name') }))
	})
	it('names the JSON to add when kit.host is absent', () => {
		writeFileSync(join(dir, 'package.json'), JSON.stringify({ name: 'blog' }))
		expect(() => project()).toThrow(expect.objectContaining({ code: 'host_unknown', next: expect.stringContaining('"kit": { "host": "apps.example.com" }') }))
	})
	it.each(['../gp.test', 'GP.test', 'localhost', 'gp.test/', 'gp..test', '-gp.test', 'gp.test ', 1])('refuses kit.host %j, which also names a directory', host => {
		writeFileSync(join(dir, 'package.json'), JSON.stringify({ name: 'blog', kit: { host } }))
		expect(() => project()).toThrow(expect.objectContaining({ code: 'host_unknown' }))
	})
})

describe('environmentOf', () => {
	// The developer never names an environment; the branch decides.
	it('production branches deploy production', () => {
		expect(environmentOf('main')).toBeUndefined()
		expect(environmentOf('master')).toBeUndefined()
		expect(environmentOf('production')).toBeUndefined()
	})

	it('the staging branch deploys staging', () => {
		expect(environmentOf('staging')).toBe('staging')
	})

	// The label derives from the branch NAME, not the commit: the preview
	// keeps its URL while the branch advances. Pinned literals, so a hash
	// or slice change cannot silently move every preview URL.
	it('any other branch is a preview named by its branch hash', () => {
		expect(environmentOf('feature/login')).toBe('df7c7a')
		expect(environmentOf('fix-nav')).toBe('e3a2f6')
	})

	// The hash label always fits the segment grammar deploy.sh enforces.
	it('the label is six lowercase hex characters', () => {
		expect(environmentOf('AnY/wEiRd branch~name!')).toMatch(/^[0-9a-f]{6}$/)
	})
})

describe('currentBranch', () => {
	it('reads the branch of this repository', () => {
		expect(currentBranch(fileURLToPath(new URL('..', import.meta.url)))).toMatch(/^[^\s]+$/)
	})

	it('reads the branch before the first commit', () => {
		expect(currentBranch(dir)).toBe('main')
	})

	it('refuses a detached HEAD and a directory outside Git with branch_unknown', () => {
		git(dir, '-c', 'user.name=t', '-c', 'user.email=t@t', 'commit', '-q', '--allow-empty', '-m', 'first')
		git(dir, 'checkout', '-q', '--detach')
		expect(() => currentBranch(dir)).toThrow(expect.objectContaining({ code: 'branch_unknown', message: expect.stringMatching(/detached/) }))
		const outside = mkdtempSync(join(tmpdir(), 'ajo-nogit-'))
		try {
			expect(() => currentBranch(outside)).toThrow(expect.objectContaining({ code: 'branch_unknown', next: 'git init -b main' }))
		} finally { rmSync(outside, { recursive: true, force: true }) }
	})
})

describe('SSH deploy', () => {
	it.each([['main', 'blog', 'production'], ['staging', 'staging.blog', 'staging'], ['fix-nav', 'e3a2f6.blog', 'preview']])(
		'on branch %s builds with kit, sends the Node-written archive of %s with the host key file and port, and prints the URL', async (branch, unit, environment) => {
			const identity = access()
			git(dir, 'symbolic-ref', 'HEAD', 'refs/heads/' + branch)
			const sent = host(['[ajo] target ajo-ops@127.0.0.1', '[ajo] deploying ' + unit, `app-deploy: url https://${unit}.gp.test`, 'app-deploy: https ready', 'app-deploy: succeeded ready v100'])
			const outcome = await deploy()

			const [build] = vi.mocked(childProcess.spawn).mock.calls
			expect(build[1]).toEqual([...process.execArgv, process.argv[1], 'build', '--json'])
			expect(build[2]).toMatchObject({ stdio: ['ignore', 'pipe', 'pipe'] })
			const file = sent[0].args[1]
			expect(sent[0].args).toEqual([script, file, identity, 'ajo-ops@127.0.0.1', unit, '--known-hosts', join(dirname(file), 'known_hosts'), '--port', '2222'])
			expect(sent[0].mode).toBe(0o600)
			expect(sent[0].bytes.equals(archive(dir))).toBe(true)
			expect(existsSync(dirname(file))).toBe(false)
			expect(outcome.result).toEqual({ app: 'blog', unit, environment, url: `https://${unit}.gp.test`, https: 'ready', version: 'v100', id: null })
			expect(reports).toContain('○ deploying ' + unit)
			expect(reports.at(-1)).toBe(`✓ blog is live: https://${unit}.gp.test`)
			expect(reports.join('\n')).not.toMatch(/→|\x1b/)
		})

	it('passes a pending certificate through as a success with a next step', async () => {
		access()
		host(['app-deploy: url https://blog.gp.test', 'app-deploy: https pending name_unreachable', 'app-deploy: succeeded ready v2'])
		const outcome = await deploy()
		expect(outcome.result).toMatchObject({ https: 'pending name_unreachable' })
		expect(outcome.next).toBe('The host requests the certificate again by itself: every minute while it has no certificate for its own name, else every 15 minutes, '
			+ 'and less often (up to once a day) after failed attempts; until then https://blog.gp.test answers over HTTP')
		expect(reports.at(-1)).toBe('✓ blog is live: https://blog.gp.test (HTTPS pending name_unreachable)')
	})

	it('names the missing secrets and where to set them on env_missing', async () => {
		access()
		host(['app-deploy: missing MAIL_URL MAIL_TOKEN', 'app-deploy: refused env_missing v3'], [], 1)
		await expect(deploy()).rejects.toMatchObject({
			code: 'env_missing', message: 'The host has no MAIL_URL, MAIL_TOKEN for blog',
			next: 'Set them at https://gp.test/apps/blog/settings/secrets, then pnpm kit deploy',
		})
	})

	it('passes a failed replacement and the candidate log through as details', async () => {
		access()
		host(['app-deploy: failed previous_restored v4'], ['app-deploy: cause [ajo] [error] boom'], 1)
		await expect(deploy()).rejects.toMatchObject({ code: 'deploy_failed', message: expect.stringContaining('previous_restored') })
		expect(reports).toContain('  app-deploy: cause [ajo] [error] boom')
	})

	it('prints only its own lines: the build\'s tools and the host\'s helpers stay out of a success', async () => {
		access()
		git(dir, 'symbolic-ref', 'HEAD', 'refs/heads/fix-nav')
		vi.mocked(childProcess.spawn).mockImplementation(((command: string) => command === process.execPath
			? built(undefined, ['[unocss] "virtual:uno.css" is being imported multiple times', '✓ Staged .ajo',
				'[ajo] [warn] scan uncertainty in server/entry.js: iterator-helpers:property-receiver', '✓ Sealed dist/ajo'])
			: child(['[ajo] target ajo-ops@127.0.0.1', '[ajo] copying the archive', '[ajo] deploying e3a2f6.blog', 'Loaded image: localhost/e3a2f6.blog:v5',
				'4f1e57564e624c0a15c7d3065c85bd624b2718c08349f83442959826ef72bb75', 'app-vhost: e3a2f6.blog.gp.test -> 127.0.0.1:8081',
				'preview-link: https://e3a2f6.blog.gp.test/?preview=0123', 'app-deploy: url https://e3a2f6.blog.gp.test', 'app-deploy: https ready',
				'app-deploy: succeeded ready v5'], ['Getting image source signatures', 'Writing manifest to image destination'])) as any)
		await deploy()
		expect(reports).toEqual(['○ Branch fix-nav: preview e3a2f6 (e3a2f6.blog)', '○ Build and seal', '○ Package blog', '○ Send to gp.test',
			'○ target ajo-ops@127.0.0.1', '○ copying the archive', '○ deploying e3a2f6.blog', '○ Preview link: https://e3a2f6.blog.gp.test/?preview=0123',
			'✓ blog is live: https://e3a2f6.blog.gp.test'])
	})

	it.each([
		[['Host key verification failed.'], [], 'host_key_untrusted'],
		[['ajo-ops@127.0.0.1: Permission denied (publickey).'], [], 'credential_rejected'],
		[['[ajo] [error] ajo-ops@127.0.0.1 refused the deploy: SSH failed or the storage reserve is too low'], [], 'host_unreachable'],
		[[], ['[ajo] deploying blog'], 'deploy_unconfirmed'],
		[['mkdir: Permission denied'], ['[ajo] deploying blog'], 'deploy_unconfirmed'],
	])('reads SSH stderr %j with stdout %j as %s', async (stderr, stdout, code) => {
		access()
		host(stdout, stderr, 255)
		await expect(deploy()).rejects.toMatchObject({ code })
	})

	it('names the host key file, not its private copy, when the key does not match', async () => {
		access()
		host([], ['Host key verification failed.'], 255)
		const known = join(hosts, 'gp.test', 'known_hosts')
		await expect(deploy()).rejects.toMatchObject({ code: 'host_key_untrusted', message: expect.stringContaining(known), next: expect.stringContaining(known) })
	})

	it('trusts the host key text it validated, even when the host key file changes during the build', async () => {
		access()
		const known = join(hosts, 'gp.test', 'known_hosts')
		const trusted: { path: string; mode: number; text: string }[] = []
		vi.mocked(childProcess.spawn).mockImplementation(((command: string, args: string[]) => {
			if (command === process.execPath) {
				writeFileSync(known, '[127.0.0.1]:2222 ssh-ed25519 BBBB\n')
				return built()
			}
			trusted.push({ path: args[6], mode: statSync(args[6]).mode & 0o777, text: readFileSync(args[6], 'utf8') })
			return child(['app-deploy: url https://blog.gp.test', 'app-deploy: succeeded ready v1'])
		}) as any)
		await deploy()
		expect(trusted).toEqual([{ path: expect.not.stringContaining(hosts), mode: 0o600, text: '[127.0.0.1]:2222 ssh-ed25519 AAAA\n' }])
		expect(existsSync(trusted[0].path)).toBe(false)
	})

	it.each([['known_hosts', 0o666], ['host.json', 0o640]])('refuses a %s mode %o before building', async (name, mode) => {
		access()
		chmodSync(join(hosts, 'gp.test', name), mode)
		await expect(deploy()).rejects.toMatchObject({ code: 'credential_missing', next: expect.stringMatching(/^chmod 6[04][04] /) })
		expect(childProcess.spawn).not.toHaveBeenCalled()
	})

	it('refuses SSH access without a recorded host key before building', async () => {
		access()
		rmSync(join(hosts, 'gp.test', 'known_hosts'))
		await expect(deploy()).rejects.toMatchObject({ code: 'host_key_untrusted' })
		expect(childProcess.spawn).not.toHaveBeenCalled()
	})

	it('sends a host kit host create made back to it for its host key, never to record one by hand', async () => {
		const identity = access()
		const directory = join(hosts, 'gp.test')
		rmSync(join(directory, 'known_hosts'))
		// As kit host create --provider digitalocean leaves it while it waits for DNS.
		writeFileSync(join(directory, 'host.json'), JSON.stringify({ provider: 'digitalocean', region: 'nyc3', key: 11, release: 'hostimage-0123456789abcdef',
			image: 7, droplet: 99, ssh: { address: '203.0.113.7', port: 22, identity } }))
		await expect(deploy()).rejects.toMatchObject({ code: 'host_key_untrusted', next: 'pnpm kit host create --provider digitalocean --name gp.test' })
		// SSH access recorded by hand has no command to pin its key.
		writeFileSync(join(directory, 'host.json'), JSON.stringify({ ssh: { address: '203.0.113.7', port: 22, identity } }))
		await expect(deploy()).rejects.toMatchObject({ code: 'host_key_untrusted', next: `Record the host's verified SSH key in ${join(directory, 'known_hosts')}` })
		expect(childProcess.spawn).not.toHaveBeenCalled()
	})

	it('refuses a host.json that is not an object with host_unknown', async () => {
		access()
		writeFileSync(join(hosts, 'gp.test', 'host.json'), '[]')
		await expect(deploy()).rejects.toMatchObject({ code: 'host_unknown' })
	})

	it.each([{ port: 0 }, { port: '22' }, { address: '-oproxycommand=id' }, { address: '::1' }, { identity: 'id_ed25519' }, { user: 'root' }])(
		'refuses host.json SSH access %j with host_unknown before building', async ssh => {
			access(ssh)
			await expect(deploy()).rejects.toMatchObject({ code: 'host_unknown' })
			expect(childProcess.spawn).not.toHaveBeenCalled()
		})

	it('refuses an SSH identity inside dist/ajo, also through a link, before building', async () => {
		const inside = join(dir, 'dist', 'ajo', 'id_ed25519')
		writeFileSync(inside, 'key', { mode: 0o600 })
		access({ identity: inside })
		await expect(deploy()).rejects.toMatchObject({ code: 'credential_missing', message: expect.stringContaining('dist/ajo') })
		symlinkSync(inside, join(root, 'linked'))
		access({ identity: join(root, 'linked') })
		await expect(deploy()).rejects.toMatchObject({ code: 'credential_missing', message: expect.stringContaining('dist/ajo') })
		expect(childProcess.spawn).not.toHaveBeenCalled()
	})

	it('stops on a kit build failure with its own code and next step', async () => {
		access()
		vi.mocked(childProcess.spawn).mockImplementation((() => built({ ok: false, error: { code: 'build_failed', message: 'closed graph' }, next: 'Fix it' },
			['[vite] error during build:', 'src/app.tsx (3:1): closed graph', '✗ closed graph', 'next: Fix it'])) as any)
		await expect(deploy()).rejects.toMatchObject({ code: 'build_failed', message: 'closed graph', next: 'Fix it' })
		// The build's lines are details of this command's failure, whose ✗ and next: lines the runner prints.
		expect(reports.slice(-2)).toEqual(['  [vite] error during build:', '  src/app.tsx (3:1): closed graph'])
		vi.mocked(childProcess.spawn).mockImplementation((() => built({ ok: true, result: { staged: '.ajo', sealed: false }, next: 'install the pair' })) as any)
		await expect(deploy()).rejects.toMatchObject({ code: 'seal_failed', next: 'install the pair' })
		expect(vi.mocked(childProcess.spawn).mock.calls.every(([command]) => command === process.execPath)).toBe(true)
	})

	it('refuses to seal off Linux x64 with platform_unsupported', async () => {
		access()
		const platform = Object.getOwnPropertyDescriptor(process, 'platform')!
		Object.defineProperty(process, 'platform', { ...platform, value: 'darwin' })
		try {
			await expect(deploy()).rejects.toMatchObject({ code: 'platform_unsupported' })
		} finally { Object.defineProperty(process, 'platform', platform) }
		expect(childProcess.spawn).not.toHaveBeenCalled()
	})
})

describe('token deploy', () => {
	const success = { id: 'ab'.repeat(16), state: 'succeeded', detail: 'ready', version: 'v7', url: 'https://blog.gp.test', https: 'ready' }
	function remote() {
		const transport = { send: vi.fn().mockResolvedValue(success), resume: vi.fn().mockResolvedValue(success) }
		vi.mocked(upload.uploader).mockReturnValue(transport as any)
		vi.mocked(childProcess.spawn).mockImplementation((() => built()) as any)
		return transport
	}

	it('sends the Node-written archive only to https://<host> and never hands the token to a child', async () => {
		const file = token()
		const transport = remote()
		const sent: Buffer[] = []
		transport.send.mockImplementation(async (path: string) => { sent.push(readFileSync(path)); return success })
		const outcome = await deploy()
		expect(upload.uploader).toHaveBeenCalledWith('https://gp.test', file, 'blog', { report: expect.any(Function) })
		expect(sent).toHaveLength(1)
		expect(sent[0].equals(archive(dir))).toBe(true)
		expect(outcome.result).toMatchObject({ url: 'https://blog.gp.test', id: 'ab'.repeat(16) })
		const children = JSON.stringify(vi.mocked(childProcess.spawn).mock.calls)
		expect(children).not.toContain(file)
		expect(children).not.toContain('synthetic-command-token-private')
		expect(reports.join(' ')).not.toContain('synthetic-command-token-private')
	})

	it('uses the SSH access when both are recorded', async () => {
		token()
		access()
		host(['app-deploy: url https://blog.gp.test', 'app-deploy: succeeded ready v1'])
		await deploy()
		expect(upload.uploader).not.toHaveBeenCalled()
	})

	it('resumes with the token even when SSH access is recorded, and builds nothing', async () => {
		token()
		access()
		const transport = remote()
		transport.resume.mockResolvedValue({ id: 'cd'.repeat(16), state: 'failed', detail: 'previous_restored', version: 'v8' })
		await expect(deploy({ resume: 'cd'.repeat(16) })).rejects.toMatchObject({ code: 'deploy_failed', message: expect.stringContaining('cd'.repeat(16)) })
		expect(transport.resume).toHaveBeenCalledWith('cd'.repeat(16))
		expect(transport.send).not.toHaveBeenCalled()
		expect(childProcess.spawn).not.toHaveBeenCalled()
	})

	it.each([
		[new upload.Failure('The deployment request returned HTTP 403', 'credential_rejected', 'http', 403), 'credential_rejected', /account\/tokens/],
		[new upload.Failure('unconfirmed', 'deploy_unconfirmed', 'protocol', 0, 'pnpm kit deploy --resume ' + 'ab'.repeat(16)), 'deploy_unconfirmed', /--resume a/],
		[new upload.Failure('offline', 'host_unreachable', 'network'), 'host_unreachable', /https:\/\/gp\.test/],
	])('gives transport failure %#, %s, its next step', async (error, code, next) => {
		token()
		remote().send.mockRejectedValue(error)
		await expect(deploy()).rejects.toMatchObject({ code, next: expect.stringMatching(next) })
	})

	it('refuses a real token file others can read before building', async () => {
		const file = token()
		chmodSync(file, 0o644)
		await expect(deploy()).rejects.toMatchObject({ code: 'credential_missing', next: 'chmod 600 ' + file })
		expect(childProcess.spawn).not.toHaveBeenCalled()
	})

	it.each(['admin', 'host'])('refuses the name %s over a token', async app => {
		writeFileSync(join(dir, 'package.json'), JSON.stringify({ name: app, kit: { host: 'gp.test' } }))
		token(app)
		await expect(deploy()).rejects.toMatchObject({ code: 'name_invalid' })
		expect(upload.uploader).not.toHaveBeenCalled()
	})
})

describe('token deploy to a local host', () => {
	const name = 'notes.localhost'
	const id = 'ab'.repeat(16)
	const actual = vi.importActual<typeof upload>('../src/upload.ts')
	const machine = () => ca.root(join(root, 'config', 'ajo', 'ca'))
	let close = async () => {}
	afterEach(async () => {
		await close()
		close = async () => {}
	})

	/** Points the App at `host`, with its token, and answers kit build. */
	function at(host: string) {
		writeFileSync(join(dir, 'package.json'), JSON.stringify({ name: 'blog', kit: { host } }))
		mkdirSync(join(hosts, host, 'tokens'), { recursive: true })
		writeFileSync(join(hosts, host, 'tokens', 'blog'), 'synthetic-command-token-private', { mode: 0o600 })
		vi.mocked(childProcess.spawn).mockImplementation((() => built()) as any)
	}

	/**
	 * The admin's upload API on a loopback port, with a certificate for the local
	 * host's names that `issuer` made. kit deploy sends to `https://<host>`: only
	 * the port is the test's, and gp.test is `localhost`, a name Node resolves.
	 */
	async function admin(issuer: ca.Root) {
		const seen: { method?: string; path?: string; authorization?: string; length?: string; chunked?: string }[] = []
		let reserved = {}
		let offset = 0
		const server = await served(issuer, [name, 'localhost'], (request, response) => {
			const chunks: Buffer[] = []
			request.on('data', (chunk: Buffer) => chunks.push(chunk)).on('end', () => {
				const body = Buffer.concat(chunks)
				const { method, url: path, headers } = request
				seen.push({ method, path, authorization: headers.authorization, length: headers['content-length'], chunked: headers['transfer-encoding'] })
				const reply = (status: number, value?: object) => { response.writeHead(status); response.end(value && JSON.stringify(value)) }
				if (method === 'POST' && path === '/api/uploads') { reserved = JSON.parse(body.toString()); return reply(201, { id, ...reserved, offset, state: 'receiving' }) }
				if (method === 'PUT') { offset += body.length; return reply(200, { id, ...reserved, offset, state: 'receiving' }) }
				if (method === 'POST') return reply(200, { id, ...reserved, state: 'succeeded', detail: 'ready', version: 'v1', url: 'https://blog.' + name, https: 'ready' })
				reply(204)
			})
		})
		close = server.close
		const { uploader } = await actual
		vi.mocked(upload.uploader).mockImplementation((origin, ...rest) => uploader(origin.replace('gp.test', 'localhost') + ':' + server.port, ...rest))
		return seen
	}

	it('verifies a .localhost host with this machine\'s root only and resolves it to loopback', async () => {
		at(name)
		const trusted = machine()
		const foreign = await admin(ca.root(join(root, 'other')))
		await expect(deploy()).rejects.toMatchObject({ code: 'host_unreachable', message: expect.stringContaining('reservation was not confirmed') })
		expect(foreign).toEqual([])
		await close()
		const seen = await admin(trusted)
		await expect(deploy()).resolves.toMatchObject({ result: { url: 'https://blog.' + name, https: 'ready', id } })
		expect(seen.map(request => request.method + ' ' + request.path)).toEqual([
			'POST /api/uploads', 'PUT /api/uploads/' + id, 'POST /api/uploads/' + id + '/deploy', 'DELETE /api/uploads/' + id,
		])
		expect(seen.every(request => request.authorization === 'Bearer synthetic-command-token-private' && request.chunked === undefined)).toBe(true)
		expect(seen.slice(0, 2).every(request => Number(request.length) > 0)).toBe(true)
	})

	it('keeps Node\'s default trust and resolver for any other host', async () => {
		const seen = await admin(machine())
		at('gp.test')
		await expect(deploy()).rejects.toMatchObject({ code: 'host_unreachable' })
		expect(seen).toEqual([])
		expect(upload.local).not.toHaveBeenCalled()
		at(name)
		await expect(deploy()).resolves.toMatchObject({ result: { url: 'https://blog.' + name } })
	})

	it.each(['missing', 'writable by others'])('stops before building when the local root is %s', async state => {
		at(name)
		if (state !== 'missing') {
			machine()
			chmodSync(join(root, 'config', 'ajo', 'ca', 'root.pem'), 0o666)
		}
		for (const resume of [undefined, id]) {
			await expect(deploy({ resume })).rejects.toMatchObject({ code: 'credential_missing', next: 'pnpm kit host create --provider local --name ' + name })
		}
		expect(childProcess.spawn).not.toHaveBeenCalled()
		expect(upload.uploader).not.toHaveBeenCalled()
	})
})

describe('credential store', () => {
	it('names the token file to create when the host has no record', async () => {
		rmSync(join(hosts, 'gp.test'), { recursive: true })
		await expect(deploy()).rejects.toMatchObject({ code: 'host_unknown', next: expect.stringContaining(join(hosts, 'gp.test', 'tokens', 'blog')) })
	})

	it('says credential_missing for a host record without SSH access or token', async () => {
		writeFileSync(join(hosts, 'gp.test', 'host.json'), JSON.stringify({ provider: 'local' }), { mode: 0o600 })
		await expect(deploy()).rejects.toMatchObject({ code: 'credential_missing', next: expect.stringContaining('https://gp.test/account/tokens') })
	})

	it('ignores a relative XDG_CONFIG_HOME and uses ~/.config', async () => {
		vi.stubEnv('XDG_CONFIG_HOME', 'config')
		vi.stubEnv('HOME', join(root, 'home'))
		await expect(deploy()).rejects.toMatchObject({ code: 'host_unknown', message: expect.stringContaining(join(root, 'home', '.config', 'ajo', 'hosts', 'gp.test')) })
	})
})
