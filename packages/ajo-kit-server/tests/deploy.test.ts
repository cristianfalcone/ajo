import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import * as childProcess from 'node:child_process'
import * as upload from '../src/upload.ts'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { appName, buildContext, currentBranch, deploy, environmentOf, plan, register, script, type Step } from '../src/commands.ts'

vi.mock('node:child_process', async importOriginal => {
	const original = await importOriginal<typeof import('node:child_process')>()
	return { ...original, spawnSync: vi.fn(original.spawnSync) }
})
vi.mock('../src/upload.ts', { spy: true })

describe('register', () => {
	it('wires both identity transports and observation with the deploy command', () => {
		const usages: string[] = []
		const flags: string[] = []
		let action: unknown
		const cli = {
			command(usage: string) { usages.push(usage); return cli },
			describe() { return cli },
			option(flag: string) { flags.push(flag); return cli },
			action(fn: unknown) { action = fn; return cli },
		}
		register(cli)
		expect(usages).toEqual(['deploy <target>'])
		expect(flags.join(' ')).toContain('--key')
		expect(flags.join(' ')).toContain('--name')
		expect(flags.join(' ')).toContain('--token')
		expect(flags.join(' ')).toContain('--resume')
		expect(typeof action).toBe('function')
	})
})

describe('plan', () => {
	it('builds, saves, then hands the archive to deploy.sh in that order', () => {
		const where = { context: '/ws', file: '/ws/packages/admin/Containerfile' }
		const steps = plan('ajo-ops@host.example', 'admin', '/keys/id', '/tmp/admin.oci', where)
		expect(steps.map(s => s.cmd)).toEqual(['podman', 'podman', 'sh'])
		expect(steps[0].args).toEqual(['build', '-f', where.file, '-t', 'localhost/admin:deploy', where.context])
		expect(steps[1].args).toEqual(['save', '--format', 'oci-archive', '-o', '/tmp/admin.oci', 'localhost/admin:deploy'])
		expect(steps[2].args).toEqual([script, '/tmp/admin.oci', '/keys/id', 'ajo-ops@host.example', 'admin'])
	})

	it('resolves deploy.sh from the package root', () => {
		expect(script.replaceAll('\\', '/')).toMatch(/ajo-kit-server\/deploy\.sh$/)
	})
})

describe('buildContext', () => {
	it('uses the workspace root as context for a workspace member', () => {
		const dir = fileURLToPath(new URL('..', import.meta.url))
		const where = buildContext(dir)
		expect(where.context.replaceAll('\\', '/')).toMatch(/ajo-server$/)
		expect(where.file.replaceAll('\\', '/')).toMatch(/ajo-kit-server[/\\]?Containerfile$/)
	})

	it('falls back to the App directory for a standalone App', () => {
		const dir = mkdtempSync(join(tmpdir(), 'ajo-ctx-'))
		try {
			expect(buildContext(dir)).toEqual({ context: '.', file: 'Containerfile' })
		} finally {
			rmSync(dir, { recursive: true, force: true })
		}
	})
})

describe('deploy', () => {
	const posix = process.platform === 'win32' ? it.skip : it

	it.runIf(process.platform === 'win32')('refuses to run outside a POSIX environment, naming WSL', async () => {
		await expect(deploy('ajo-ops@host', { key: '/keys/id' }, () => {})).rejects.toThrow(/WSL/)
	})

	posix('requires an SSH identity, naming the flag', async () => {
		await expect(deploy('ajo-ops@host', {}, () => {})).rejects.toThrow(/--key/)
	})

	posix('rejects an unsafe App name, naming it', async () => {
		await expect(deploy('ajo-ops@host', { key: '/keys/id', name: 'Bad Name' }, () => {})).rejects.toThrow(/Bad Name/)
	})

	posix('runs the three steps against the injected runner', async () => {
		const ran: Step[] = []
		await deploy('ajo-ops@host', { key: '/keys/id', name: 'admin' }, step => { ran.push(step) })
		expect(ran.map(s => s.cmd)).toEqual(['podman', 'podman', 'sh'])
		expect(ran[2].args[3]).toBe('ajo-ops@host')
	})

	posix('stops at the first failing step and reports which one', async () => {
		const ran: string[] = []
		await expect(deploy('ajo-ops@host', { key: '/keys/id', name: 'admin' }, step => {
			ran.push(step.cmd)
			if (step.args[0] === 'save') throw new Error(`${step.title} failed with status 1`)
		})).rejects.toThrow(/save .* failed/)
		expect(ran).toEqual(['podman', 'podman'])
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

describe('plan with an environment', () => {
	it('hands --env to deploy.sh and titles the composed unit', () => {
		const where = { context: '/ws', file: '/ws/blog/Containerfile' }
		const steps = plan('ajo-ops@host', 'blog', '/keys/id', '/tmp/blog.oci', where, 'staging')
		expect(steps[2].args).toEqual([script, '/tmp/blog.oci', '/keys/id', 'ajo-ops@host', 'blog', '--env', 'staging'])
		expect(steps[2].title).toContain('staging.blog')
	})

	it('without an environment the argument list stays exactly as before', () => {
		const where = { context: '/ws', file: '/ws/blog/Containerfile' }
		const steps = plan('ajo-ops@host', 'blog', '/keys/id', '/tmp/blog.oci', where)
		expect(steps[2].args).toEqual([script, '/tmp/blog.oci', '/keys/id', 'ajo-ops@host', 'blog'])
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
	function setup(internal = false) {
		fixture = mkdtempSync(join(tmpdir(), 'ajo-command-token-'))
		const context = join(fixture, 'workspace')
		const app = join(context, 'packages', 'demo')
		mkdirSync(app, { recursive: true })
		writeFileSync(join(context, 'pnpm-workspace.yaml'), 'packages: [packages/*]\n')
		const token = join(internal ? context : fixture, 'credential')
		writeFileSync(token, 'synthetic-command-token-private', { mode: 0o600 })
		vi.spyOn(process, 'cwd').mockReturnValue(app)
		vi.mocked(childProcess.spawnSync).mockReturnValue({ pid: 0, output: [], stdout: 'staging\n', stderr: '', status: 0, signal: null })
		vi.spyOn(console, 'log').mockImplementation(() => {})
		const remote = { send: vi.fn().mockResolvedValue({ state: 'succeeded' }), resume: vi.fn().mockResolvedValue({ state: 'succeeded' }) }
		const connect = vi.mocked(upload.uploader).mockReturnValue(remote)
		return { token, remote, connect, context, app }
	}
	it('rejects mutually exclusive identities and resume without a token before any build', async () => {
		const run = vi.fn()
		await expect(deploy('https://panel.test', { key: 'key', token: 'token' }, run)).rejects.toThrow(/mutually exclusive/)
		await expect(deploy('ajo-ops@host', { key: 'key', resume: 'ab'.repeat(16) }, run)).rejects.toThrow(/requires --token/)
		expect(run).not.toHaveBeenCalled()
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
	it.each(['01234567890123456789012345678901', '123456789012345678901234567890e0'])('preserves numeric-looking resume ID %s from raw argv', async id => {
		const { token, remote } = setup()
		for (const flags of [['--resume', id], ['--resume=' + id]]) {
			const result = await action({ token, resume: Number(id) }, ['--token', token, ...flags])
			expect(result.status).toBeUndefined()
			expect(remote.resume).toHaveBeenLastCalledWith(id)
		}
		expect(remote.send).not.toHaveBeenCalled()
	})
	it('preserves the numeric token filename 0 before truthy identity guards', async () => {
		const { connect, remote } = setup()
		const id = 'ab'.repeat(16)
		const result = await action({ token: 0, resume: id }, ['--token=0', '--resume', id])
		expect(result.status).toBeUndefined()
		expect(connect).toHaveBeenCalledWith('https://panel.test', '0', 'staging.demo')
		expect(remote.resume).toHaveBeenCalledWith(id)
	})
	it.each([
		{ token: true, resume: 'ab'.repeat(16) },
		{ token: false, resume: 'ab'.repeat(16) },
		{ token: ['first', 'second'], resume: 'ab'.repeat(16) },
		{ token: '', resume: 'ab'.repeat(16) },
		{ resume: true }, { resume: false }, { resume: ['first', 'second'] },
	])('rejects bare, negated or repeated opaque options %j', async invalid => {
		const { token, remote, connect } = setup()
		const result = await action({ token, ...invalid }, ['--token', token, '--resume'])
		expect(result.status).toBe(1)
		expect(connect).not.toHaveBeenCalled()
		expect(remote.send).not.toHaveBeenCalled()
		expect(vi.mocked(childProcess.spawnSync)).not.toHaveBeenCalled()
	})
	it('refuses duplicate or post-terminator raw numeric flags instead of guessing a value', async () => {
		const { token, connect } = setup()
		const id = '01234567890123456789012345678901'
		for (const flags of [['--resume', id, '--resume=' + id], ['--', '--resume', id], []]) {
			const result = await action({ token, resume: Number(id) }, ['--token', token, ...flags])
			expect(result.status).toBe(1)
		}
		expect(connect).not.toHaveBeenCalled()
		expect(vi.mocked(childProcess.spawnSync)).not.toHaveBeenCalled()
	})
	it.each(['admin', 'host'])('rejects protected token target %s before building or HTTP', async name => {
		const { token, connect } = setup()
		const run = vi.fn()
		await expect(deploy('https://panel.test', { token, name }, run)).rejects.toThrow(/operator deployment/)
		expect(run).not.toHaveBeenCalled()
		expect(connect).not.toHaveBeenCalled()
	})
	it('shares the two Podman steps and never passes the token file or its content to a child', async () => {
		const { token, remote, connect, context, app } = setup()
		const steps: Step[] = []
		await deploy('https://panel.test', { token, name: 'demo' }, step => steps.push(step))
		expect(connect).toHaveBeenCalledWith('https://panel.test', token, 'staging.demo')
		expect(steps.map(step => step.cmd)).toEqual(['podman', 'podman'])
		expect(steps[0].args).toEqual(['build', '-f', join(app, 'Containerfile'), '-t', 'localhost/demo:deploy', context])
		expect(remote.send).toHaveBeenCalledOnce()
		expect(JSON.stringify(steps)).not.toContain(token)
		expect(JSON.stringify(steps)).not.toContain('synthetic-command-token-private')
		expect(JSON.stringify(vi.mocked(console.log).mock.calls)).not.toContain(token)
		expect(JSON.stringify(vi.mocked(console.log).mock.calls)).not.toContain('synthetic-command-token-private')
	})
	it('rejects a token anywhere inside the workspace context before build or HTTP', async () => {
		const { token, remote } = setup(true)
		const run = vi.fn()
		await expect(deploy('https://panel.test', { token, name: 'demo' }, run)).rejects.toThrow(/outside.*build context/)
		expect(run).not.toHaveBeenCalled()
		expect(remote.send).not.toHaveBeenCalled()
		expect(remote.resume).not.toHaveBeenCalled()
	})
	it('resume observes the branch target without building, even with a token inside the context', async () => {
		const { token, remote, connect } = setup(true)
		const run = vi.fn()
		const id = 'ab'.repeat(16)
		await deploy('https://panel.test', { token, name: 'demo', resume: id }, run)
		expect(connect).toHaveBeenCalledWith('https://panel.test', token, 'staging.demo')
		expect(remote.resume).toHaveBeenCalledWith(id)
		expect(remote.send).not.toHaveBeenCalled()
		expect(run).not.toHaveBeenCalled()
	})
	it('does not impose the SSH POSIX restriction on token deployment under Windows', async () => {
		const { token, remote } = setup()
		const platform = Object.getOwnPropertyDescriptor(process, 'platform')!
		Object.defineProperty(process, 'platform', { ...platform, value: 'win32' })
		try {
			await deploy('https://panel.test', { token, name: 'demo' }, () => {})
			expect(remote.send).toHaveBeenCalledOnce()
			await expect(deploy('ajo-ops@host', { key: 'key', name: 'demo' }, () => {})).rejects.toThrow(/WSL/)
		} finally { Object.defineProperty(process, 'platform', platform) }
	})
})
