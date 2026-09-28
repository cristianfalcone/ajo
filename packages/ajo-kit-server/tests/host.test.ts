import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { register } from '../src/commands.ts'
import * as local from '../src/host/local.ts'

vi.mock('../src/host/local.ts', { spy: true })

let root: string
let hosts: string
let reports: string[]
let commands: Record<string, any>

const made = { release: 'hostimage-0123456789abcdef', admin: 'https://notes.localhost', claim: 'https://notes.localhost/claim/ajoinv_0123456789abcdef', root: '/config/ajo/ca/root.pem' }

beforeEach(() => {
	root = mkdtempSync(join(tmpdir(), 'ajo-host-'))
	hosts = join(root, 'config', 'ajo', 'hosts')
	reports = []
	commands = {}
	register({ command: (usage: string, command: unknown) => { commands[usage] = command } })
	vi.stubEnv('XDG_CONFIG_HOME', join(root, 'config'))
	vi.spyOn(process, 'cwd').mockReturnValue(root)
	vi.mocked(local.create).mockResolvedValue(made)
})
afterEach(() => {
	vi.unstubAllEnvs()
	vi.mocked(local.create).mockReset()
	rmSync(root, { recursive: true, force: true })
})

const create = (options: object) => commands['host create'].action({ args: [], options, report: (line: string) => reports.push(line) })
const remove = (host: string) => commands['host delete <host>'].action({ args: [host], report: (line: string) => reports.push(line) })

describe('register', () => {
	it('adds kit host create with --provider and --name, and kit host delete <host>', () => {
		expect(Object.keys(commands)).toEqual(['deploy', 'host create', 'host delete <host>'])
		expect(Object.keys(commands['host create'].options)).toEqual(['provider', 'name'])
		expect(commands['host delete <host>'].options).toBeUndefined()
	})
})

describe('host create', () => {
	it('needs a known provider and a full .localhost name before anything runs', async () => {
		await expect(create({ name: 'notes.localhost' })).rejects.toMatchObject({ code: 'provider_unknown', next: 'pnpm kit host create --provider local --name notes.localhost' })
		await expect(create({ provider: 'aws', name: 'notes.localhost' })).rejects.toMatchObject({ code: 'provider_unknown' })
		for (const name of [undefined, 'localhost', 'notes.example.com', 'Notes.localhost', 'a..localhost']) {
			await expect(create({ provider: 'local', name })).rejects.toMatchObject({ code: 'name_invalid' })
		}
		expect(local.create).not.toHaveBeenCalled()
	})

	it('prints the admin, the claim link and the trust steps, and writes kit.host in a project keeping its indentation', async () => {
		writeFileSync(join(root, 'package.json'), '{\n  "name": "notes",\n  "kit": {\n    "engine": {}\n  }\n}\n')
		const outcome = await create({ provider: 'local', name: 'notes.localhost' })
		expect(outcome.result).toEqual({ host: 'notes.localhost', provider: 'local', ...made, project: true })
		expect(outcome.next).toBe('Trust the root, open the claim link, then pnpm kit deploy')
		expect(readFileSync(join(root, 'package.json'), 'utf8')).toBe('{\n  "name": "notes",\n  "kit": {\n    "engine": {},\n    "host": "notes.localhost"\n  }\n}\n')
		expect(reports).toContain(`  Claim the admin (single use, 24 hours): ${made.claim}`)
		expect(reports.join('\n')).toContain(`import ${made.root} as a certificate authority for websites`)
		expect(reports.join('\n')).not.toMatch(/[→↗—–]/)
	})

	it('says so when the admin has no claim link left to show', async () => {
		vi.mocked(local.create).mockResolvedValue({ ...made, claim: null })
		writeFileSync(join(root, 'package.json'), '{ "name": "notes" }\n')
		const outcome = await create({ provider: 'local', name: 'notes.localhost' })
		expect(outcome.result.claim).toBeNull()
		expect(outcome.next).toBe('Trust the root, sign in to the admin, then pnpm kit deploy')
		expect(reports.join('\n')).not.toContain('single use')
		expect(reports).toContain('  No claim link: the admin is claimed, or its link expired (if no owner can sign in: pnpm kit host delete notes.localhost, then create it again)')
	})

	it('outside a project writes no file and names the next step', async () => {
		const outcome = await create({ provider: 'local', name: 'notes.localhost' })
		expect(outcome.result.project).toBe(false)
		expect(outcome.next).toContain('"kit": { "host": "notes.localhost" }')
		expect(existsSync(join(root, 'package.json'))).toBe(false)
	})
})

describe('host delete', () => {
	it('refuses an unknown name and a host kit host create did not make, keeping its files', async () => {
		await expect(remove('notes.localhost')).rejects.toMatchObject({ code: 'host_unknown' })
		await expect(remove('../ajo')).rejects.toMatchObject({ code: 'host_unknown' })
		const dir = join(hosts, 'apps.example.com')
		mkdirSync(join(dir, 'tokens'), { recursive: true })
		writeFileSync(join(dir, 'tokens', 'blog'), 'synthetic-command-token-private', { mode: 0o600 })
		await expect(remove('apps.example.com')).rejects.toMatchObject({ code: 'host_unknown' })
		writeFileSync(join(dir, 'host.json'), JSON.stringify({ ssh: { address: 'apps.example.com', port: 22, identity: '/key' } }), { mode: 0o600 })
		await expect(remove('apps.example.com')).rejects.toMatchObject({ code: 'host_unknown' })
		expect(existsSync(join(dir, 'tokens', 'blog'))).toBe(true)
		expect(local.remove).not.toHaveBeenCalled()
	})

	it('removes a local host', async () => {
		const dir = join(hosts, 'notes.localhost')
		mkdirSync(dir, { recursive: true, mode: 0o700 })
		writeFileSync(join(dir, 'host.json'), JSON.stringify({ provider: 'local', release: made.release, ssh: { address: '127.0.0.1', port: 2222, identity: join(dir, 'id_ed25519') } }), { mode: 0o600 })
		expect(await remove('notes.localhost')).toEqual({ result: { host: 'notes.localhost', deleted: true } })
		expect(existsSync(dir)).toBe(false)
		expect(reports).toEqual(['✓ Deleted notes.localhost'])
	})
})
