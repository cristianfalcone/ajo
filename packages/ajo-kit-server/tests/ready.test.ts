import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { claim, pin } from '../src/host/ready.ts'
import { fake as tool, web } from './fakes.ts'

vi.mock('node:https', async importOriginal => (await import('./fakes.ts')).https(await importOriginal()))

const host = 'notes.localhost'
let root: string
let bin: string
const fake = (name: string, output: string, status = 0) => tool(bin, name, output, status)
const known = () => join(root, 'known_hosts')

beforeEach(() => {
	root = mkdtempSync(join(tmpdir(), 'ajo-ready-'))
	bin = join(root, 'bin')
	mkdirSync(bin)
	vi.stubEnv('PATH', bin)
	Object.assign(web, { answer: undefined, requests: [] })
})
afterEach(() => {
	vi.unstubAllEnvs()
	rmSync(root, { recursive: true, force: true })
})

describe('pin', () => {
	const key = '[127.0.0.1]:2222 ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIA'
	const fingerprint = 'SHA256:' + 'k'.repeat(43)
	const listed = `ssh-ed25519 ${fingerprint}\n`
	const ssh = { address: '127.0.0.1', port: 2222 }

	it('pins the key the SSH port presents when it has the fingerprint the host lists over HTTPS', () => {
		const scanned = fake('ssh-keyscan', key + '\n')
		fake('ssh-keygen', `256 ${fingerprint} no comment (ED25519)\n`)
		expect(pin(host, listed, ssh, known())).toBe(fingerprint)
		expect(scanned()).toEqual(['-p', '2222', '-t', 'ed25519', '127.0.0.1'])
		expect(readFileSync(known(), 'utf8')).toBe(key + '\n')
	})

	it('pins port 22 under the bare address, as known_hosts names it', () => {
		const line = '203.0.113.7 ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIA'
		const scanned = fake('ssh-keyscan', line + '\n')
		fake('ssh-keygen', `256 ${fingerprint} no comment (ED25519)\n`)
		expect(pin('apps.example.com', listed, { address: '203.0.113.7', port: 22 }, known())).toBe(fingerprint)
		expect(scanned()).toEqual(['-p', '22', '-t', 'ed25519', '203.0.113.7'])
		expect(readFileSync(known(), 'utf8')).toBe(line + '\n')
	})

	it('refuses a key with another fingerprint and writes nothing', () => {
		fake('ssh-keyscan', key + '\n')
		fake('ssh-keygen', `256 SHA256:${'m'.repeat(43)} no comment (ED25519)\n`)
		expect(() => pin(host, listed, ssh, known())).toThrow(expect.objectContaining({ code: 'host_key_untrusted', message: expect.stringContaining('is not the one') }))
		expect(existsSync(known())).toBe(false)
	})

	it('waits while the port presents no key', () => {
		fake('ssh-keyscan', '', 1)
		fake('ssh-keygen', `256 ${fingerprint} no comment (ED25519)\n`)
		expect(pin(host, listed, ssh, known())).toBeUndefined()
		expect(existsSync(known())).toBe(false)
	})

	it('refuses a list that is not exactly one ed25519 fingerprint, before scanning', () => {
		const scanned = fake('ssh-keyscan', key + '\n')
		fake('ssh-keygen', `256 ${fingerprint} no comment (ED25519)\n`)
		for (const bad of ['', listed + listed, `ssh-rsa ${fingerprint}\n`, `ssh-ed25519 ${fingerprint}`, `ssh-ed25519 SHA256:${'k'.repeat(42)}\n`, `ssh-ed25519 ${fingerprint} x\n`]) {
			expect(() => pin(host, bad, ssh, known())).toThrow(expect.objectContaining({ code: 'host_key_untrusted', message: expect.stringContaining('does not list one SSH key') }))
		}
		expect(scanned()).toBeUndefined()
		expect(existsSync(known())).toBe(false)
	})
})

describe('claim', () => {
	const path = '/claim/ajoinv_0123456789abcdef'
	const page = (invite: object | null) => ({ status: 200, body: JSON.stringify({ data: [{}, { invite }], head: {} }) })
	const ssh = () => ({ address: '127.0.0.1', port: 2222, identity: join(root, 'id_ed25519') })
	const tls = { ca: 'pem' }

	it('reads the last invitation over SSH with no SSH configuration file, only the host identity and the pinned key', async () => {
		const args = fake('ssh', path + '\n')
		web.answer = page({ role: 'owner', name: '' })
		expect(await claim(host, ssh(), known(), tls)).toBe(`https://${host}${path}`)
		expect(args()!.slice(0, 4)).toEqual(['-F', 'none', '-i', ssh().identity])
		expect(args()).toEqual(expect.arrayContaining(['IdentitiesOnly=yes', `UserKnownHostsFile=${known()}`, 'GlobalKnownHostsFile=/dev/null', 'StrictHostKeyChecking=yes', 'ajo-ops@127.0.0.1']))
		expect(web.requests).toEqual([expect.objectContaining({ host, path, ca: 'pem', headers: { accept: 'application/json' } })])
	})

	it('gives no link once the admin no longer presents the invitation: claimed or expired', async () => {
		fake('ssh', path + '\n')
		web.answer = page(null)
		expect(await claim(host, ssh(), known(), tls)).toBeNull()
		web.answer = { status: 404, body: 'Not Found' }
		expect(await claim(host, ssh(), known(), tls)).toBeNull()
	})

	it('gives no link when the log holds no invitation, or a line that is not a claim path', async () => {
		web.answer = page({ role: 'owner', name: '' })
		for (const line of ['', '/claim/short', '/claim/ajoinv_0123456789abcdef/../../login', '/login', `${path} x`, `https://evil.example${path}`]) {
			fake('ssh', line + '\n')
			expect(await claim(host, ssh(), known(), tls)).toBeNull()
		}
		expect(web.requests).toEqual([])
	})

	it('waits while SSH or the admin does not answer', async () => {
		fake('ssh', '', 255)
		web.answer = page({ role: 'owner', name: '' })
		expect(await claim(host, ssh(), known(), tls)).toBeUndefined()
		fake('ssh', path + '\n')
		web.answer = undefined
		expect(await claim(host, ssh(), known(), tls)).toBeUndefined()
		web.answer = { status: 502, body: 'Bad Gateway' }
		expect(await claim(host, ssh(), known(), tls)).toBeUndefined()
	})
})
