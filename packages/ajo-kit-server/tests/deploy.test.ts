import { mkdtempSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { describe, expect, it } from 'vitest'
import { appName, buildContext, deploy, plan, register, script, type Step } from '../src/commands.ts'

describe('register', () => {
	it('wires a deploy command with a target and both options', () => {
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

describe('appName', () => {
	it('reads the name of this package from its own directory', () => {
		expect(appName(fileURLToPath(new URL('..', import.meta.url)))).toBe('ajo-kit-server')
	})
})
