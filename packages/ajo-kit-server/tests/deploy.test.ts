import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs'
import * as childProcess from 'node:child_process'
import * as upload from '../src/upload.ts'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { appName, currentBranch, deploy, environmentOf, register, script } from '../src/commands.ts'
import { archive } from '../src/image.ts'

vi.mock('node:child_process', async importOriginal => {
	const original = await importOriginal<typeof import('node:child_process')>()
	return { ...original, spawnSync: vi.fn(original.spawnSync) }
})
vi.mock('../src/upload.ts', { spy: true })

describe('register', () => {
	it('wires both identity transports and observation with the deploy command', () => {
		const usages: string[] = []
		const flags: string[] = []
		const defaults: Record<string, unknown> = {}
		let action: unknown
		const cli = {
			command(usage: string) { usages.push(usage); return cli },
			describe() { return cli },
			option(flag: string, _description: string, value?: unknown) { flags.push(flag); defaults[flag] = value; return cli },
			action(fn: unknown) { action = fn; return cli },
		}
		register(cli)
		expect(usages).toEqual(['deploy <target>'])
		expect(flags.join(' ')).toContain('--key')
		expect(flags.join(' ')).toContain('--name')
		expect(flags.join(' ')).toContain('--token')
		expect(flags.join(' ')).toContain('--resume')
		// Empty-string defaults make sade keep numeric-looking IDs as exact text.
		expect(defaults['--token']).toBe('')
		expect(defaults['--resume']).toBe('')
		expect(typeof action).toBe('function')
	})
})

/** A sealed App with its engine, as kit build leaves it; the working directory for deploy. */
function sealed() {
	const dir = mkdtempSync(join(tmpdir(), 'ajo-command-'))
	const files: Record<string, string> = {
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
	vi.spyOn(process, 'cwd').mockReturnValue(dir)
	return dir
}

describe('SSH deploy', () => {
	let dir: string | undefined
	afterEach(() => {
		vi.restoreAllMocks(); vi.mocked(childProcess.spawnSync).mockReset()
		if (dir) rmSync(dir, { recursive: true, force: true })
		dir = undefined
	})

	it.runIf(process.platform !== 'win32').each([['main', 'blog'], ['staging', 'staging.blog'], ['fix-nav', 'e3a2f6.blog']])(
		'on branch %s packages the sealed App in Node and hands the archive and unit %s to deploy.sh', async (branch, unit) => {
			dir = sealed()
			const archives: Buffer[] = []
			vi.mocked(childProcess.spawnSync).mockImplementation(((cmd: string, args: string[]) => {
				if (cmd === 'sh') {
					expect(statSync(args[1]).mode & 0o777).toBe(0o600)
					archives.push(readFileSync(args[1]))
				}
				return { pid: 0, output: [], stdout: branch + '\n', stderr: '', status: 0, signal: null }
			}) as any)
			vi.spyOn(console, 'log').mockImplementation(() => {})
			await deploy('ajo-ops@host.example', { key: '/keys/id', name: 'blog' })
			const calls = vi.mocked(childProcess.spawnSync).mock.calls
			expect(calls.map(call => call[0])).toEqual(['git', 'sh'])
			const file = calls[1][1]![1]
			expect(file.replaceAll('\\', '/')).toMatch(/\/ajo-deploy-[^/]+\/blog\.oci$/)
			expect(calls[1][1]).toEqual([script, file, '/keys/id', 'ajo-ops@host.example', unit])
			expect(archives).toEqual([archive(dir)])
			expect(existsSync(dirname(file))).toBe(false)
		})

	it('resolves deploy.sh from the package root', () => {
		expect(script.replaceAll('\\', '/')).toMatch(/ajo-kit-server\/deploy\.sh$/)
	})

	it.runIf(process.platform !== 'win32')('reports a failing deploy.sh and removes the archive', async () => {
		dir = sealed()
		vi.mocked(childProcess.spawnSync).mockImplementation(((cmd: string) =>
			({ pid: 0, output: [], stdout: 'main\n', stderr: '', status: cmd === 'sh' ? 1 : 0, signal: null })) as any)
		vi.spyOn(console, 'log').mockImplementation(() => {})
		await expect(deploy('ajo-ops@host', { key: '/keys/id', name: 'blog' })).rejects.toThrow(/deploy blog to ajo-ops@host failed with status 1/)
		expect(existsSync(dirname(vi.mocked(childProcess.spawnSync).mock.calls[1][1]![1]))).toBe(false)
	})

	it.runIf(process.platform !== 'win32')('refuses an unsealed App before any transport', async () => {
		dir = sealed()
		rmSync(join(dir, 'dist'), { recursive: true })
		vi.mocked(childProcess.spawnSync).mockReturnValue({ pid: 0, output: [], stdout: 'main\n', stderr: '', status: 0, signal: null })
		vi.spyOn(console, 'log').mockImplementation(() => {})
		await expect(deploy('ajo-ops@host', { key: '/keys/id', name: 'blog' })).rejects.toThrow(/kit build/)
		expect(vi.mocked(childProcess.spawnSync).mock.calls.map(call => call[0])).toEqual(['git'])
	})
})

describe('deploy', () => {
	const posix = process.platform === 'win32' ? it.skip : it

	posix('requires an SSH identity, naming the flag', async () => {
		await expect(deploy('ajo-ops@host', {})).rejects.toThrow(/--key/)
	})

	posix.each(['Bad Name', '1app', 'app-', 'a'.repeat(33), 'app.demo'])('rejects App name %j before any step, naming it', async name => {
		await expect(deploy('ajo-ops@host', { key: '/keys/id', name })).rejects.toThrow(name)
		expect(vi.mocked(childProcess.spawnSync)).not.toHaveBeenCalled()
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

	it('the same branch always lands on the same preview', () => {
		expect(environmentOf('feature/login')).toBe(environmentOf('feature/login'))
		expect(environmentOf('feature/login')).not.toBe(environmentOf('fix-nav'))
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

	it('outside a repository, says the environment cannot be derived', () => {
		const dir = mkdtempSync(join(tmpdir(), 'ajo-nogit-'))
		try {
			expect(() => currentBranch(dir)).toThrow(/derives the environment/)
		} finally {
			rmSync(dir, { recursive: true, force: true })
		}
	})
})

describe('appName', () => {
	it('reads the name of this package from its own directory', () => {
		expect(appName(fileURLToPath(new URL('..', import.meta.url)))).toBe('ajo-kit-server')
	})
})


describe('token command', () => {
	let fixture: string | undefined
	afterEach(() => {
		vi.restoreAllMocks()
		vi.mocked(childProcess.spawnSync).mockReset()
		vi.mocked(upload.uploader).mockReset()
		if (fixture) rmSync(fixture, { recursive: true, force: true })
		fixture = undefined
	})
	function setup() {
		fixture = sealed()
		const token = join(fixture, 'credential')
		writeFileSync(token, 'synthetic-command-token-private', { mode: 0o600 })
		vi.mocked(childProcess.spawnSync).mockReturnValue({ pid: 0, output: [], stdout: 'staging\n', stderr: '', status: 0, signal: null })
		vi.spyOn(console, 'log').mockImplementation(() => {})
		const remote = { send: vi.fn().mockResolvedValue({ state: 'succeeded' }), resume: vi.fn().mockResolvedValue({ state: 'succeeded' }) }
		const connect = vi.mocked(upload.uploader).mockReturnValue(remote)
		return { token, remote, connect }
	}
	it('rejects mutually exclusive identities and resume without a token before any work', async () => {
		await expect(deploy('https://panel.test', { key: 'key', token: 'token' })).rejects.toThrow(/mutually exclusive/)
		await expect(deploy('ajo-ops@host', { key: 'key', resume: 'ab'.repeat(16) })).rejects.toThrow(/requires --token/)
		expect(vi.mocked(childProcess.spawnSync)).not.toHaveBeenCalled()
	})

	async function action(options: Record<string, unknown>, args: string[]) {
		let handler!: (target: string, options: Record<string, unknown>) => Promise<void>
		const cli = {
			command() { return cli }, describe() { return cli }, option() { return cli },
			action(fn: typeof handler) { handler = fn; return cli },
		}
		register(cli)
		const previousArgs = process.argv
		const previousExit = process.exitCode
		process.argv = ['node', 'kit', 'deploy', 'https://panel.test', ...args]
		process.exitCode = undefined
		const error = vi.spyOn(console, 'error').mockImplementation(() => {})
		try {
			await handler('https://panel.test', { name: 'demo', ...options })
			return { status: process.exitCode, errors: error.mock.calls }
		} finally { process.argv = previousArgs; process.exitCode = previousExit }
	}
	// sade hands over what mri parsed: string defaults keep the raw text, a
	// repeated flag is an array, a bare one is '' and a negated one is false.
	it.each(['01234567890123456789012345678901', '123456789012345678901234567890e0'])('passes numeric-looking resume ID %s and token path 0 through exactly', async id => {
		const { connect, remote } = setup()
		const result = await action({ token: '0', resume: id }, ['--token=0', '--resume', id])
		expect(result.status).toBeUndefined()
		expect(connect).toHaveBeenCalledWith('https://panel.test', '0', 'staging.demo')
		expect(remote.resume).toHaveBeenCalledWith(id)
		expect(remote.send).not.toHaveBeenCalled()
	})
	it.each([
		[{ token: ['first', 'second'], resume: 'ab'.repeat(16) }, ['--token', 'first', '--token', 'second', '--resume', 'ab'.repeat(16)]],
		[{ token: '', resume: 'ab'.repeat(16) }, ['--token', '--resume', 'ab'.repeat(16)]],
		[{ token: '', resume: 'ab'.repeat(16) }, ['--token=', '--resume', 'ab'.repeat(16)]],
		[{ token: false, resume: 'ab'.repeat(16) }, ['--no-token', '--resume', 'ab'.repeat(16)]],
		[{ token: 'credential', resume: '' }, ['--token', 'credential', '--resume']],
		[{ token: 'credential', resume: ['first', 'second'] }, ['--token', 'credential', '--resume', 'first', '--resume', 'second']],
	])('refuses bare, negated or repeated opaque options %j before any build or HTTP', async (options, args) => {
		const { remote, connect } = setup()
		const result = await action(options, args)
		expect(result.status).toBe(1)
		expect(result.errors.join(' ')).toMatch(/requires one explicit value/)
		expect(connect).not.toHaveBeenCalled()
		expect(remote.send).not.toHaveBeenCalled()
		expect(vi.mocked(childProcess.spawnSync)).not.toHaveBeenCalled()
	})
	it.each(['admin', 'host'])('rejects protected token target %s before packaging or HTTP', async name => {
		const { token, connect } = setup()
		await expect(deploy('https://panel.test', { token, name })).rejects.toThrow(/operator deployment/)
		expect(connect).not.toHaveBeenCalled()
	})
	it('sends the Node-written archive and never passes the token file or its content to a child', async () => {
		const { token, remote, connect } = setup()
		const sent: Buffer[] = []
		remote.send.mockImplementation(async (file: string) => { sent.push(readFileSync(file)); return { state: 'succeeded' } })
		await deploy('https://panel.test', { token, name: 'demo' })
		expect(connect).toHaveBeenCalledWith('https://panel.test', token, 'staging.demo')
		expect(sent).toEqual([archive(fixture)])
		expect(existsSync(remote.send.mock.calls[0][0])).toBe(false)
		expect(vi.mocked(childProcess.spawnSync).mock.calls.map(call => call[0])).toEqual(['git'])
		expect(JSON.stringify(vi.mocked(childProcess.spawnSync).mock.calls)).not.toContain(token)
		expect(JSON.stringify(vi.mocked(console.log).mock.calls)).not.toContain(token)
		expect(JSON.stringify(vi.mocked(console.log).mock.calls)).not.toContain('synthetic-command-token-private')
	})
	it('resume observes the branch target without packaging', async () => {
		const { token, remote, connect } = setup()
		rmSync(join(fixture!, 'dist'), { recursive: true })
		const id = 'ab'.repeat(16)
		await deploy('https://panel.test', { token, name: 'demo', resume: id })
		expect(connect).toHaveBeenCalledWith('https://panel.test', token, 'staging.demo')
		expect(remote.resume).toHaveBeenCalledWith(id)
		expect(remote.send).not.toHaveBeenCalled()
	})
	it('does not impose the SSH POSIX restriction on token deployment under Windows', async () => {
		const { token, remote } = setup()
		const platform = Object.getOwnPropertyDescriptor(process, 'platform')!
		Object.defineProperty(process, 'platform', { ...platform, value: 'win32' })
		try {
			await deploy('https://panel.test', { token, name: 'demo' })
			expect(remote.send).toHaveBeenCalledOnce()
			await expect(deploy('ajo-ops@host', { key: 'key', name: 'demo' })).rejects.toThrow(/WSL/)
		} finally { Object.defineProperty(process, 'platform', platform) }
	})
})
