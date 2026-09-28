import { spawn } from 'node:child_process'
import { EventEmitter } from 'node:events'
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { connect, createServer, type AddressInfo } from 'node:net'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { Readable } from 'node:stream'
import { fileURLToPath } from 'node:url'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { directory } from '../src/host/acme.ts'
import { claim, create, pin, record, remove } from '../src/host/local.ts'

/** This machine's /dev/kvm and ports decide nothing here: `kvm` says whether KVM is usable, `listen` fails a bind with a code, or binds anything when `free`. */
const machine = vi.hoisted(() => ({ kvm: true, listen: undefined as string | undefined }))
vi.mock('node:fs', async importOriginal => {
	const original = await importOriginal<typeof import('node:fs')>()
	return {
		...original,
		accessSync: (path: string, mode?: number) => {
			if (path !== '/dev/kvm') return original.accessSync(path, mode)
			if (!machine.kvm) throw Object.assign(new Error('EACCES'), { code: 'EACCES' })
		},
	}
})
vi.mock('node:net', async importOriginal => {
	const original = await importOriginal<typeof import('node:net')>()
	return {
		...original,
		createServer: (...args: any[]) => {
			const code = machine.listen
			if (!code) return original.createServer(...args)
			const server = new EventEmitter() as EventEmitter & Record<string, Function>
			let bound = 0
			server.listen = (port: number, _: string, done: () => void) => setImmediate(() => {
				if (code !== 'free') return server.emit('error', Object.assign(new Error(code), { code }))
				bound = port || 40000
				done()
			})
			server.address = () => ({ port: bound })
			server.close = (done: () => void) => setImmediate(done)
			return server
		},
	}
})

/** The host's HTTPS answers: `answer` for every request (none: it does not answer); `requests` holds each request's options. */
const web = vi.hoisted(() => ({ answer: undefined as { status: number; body: string } | undefined, requests: [] as any[] }))
vi.mock('node:https', async importOriginal => {
	const original = await importOriginal<typeof import('node:https')>()
	return {
		...original,
		get: (options: object, callback: (response: Readable) => void) => {
			web.requests.push(options)
			const request = Object.assign(new EventEmitter(), { destroy() {} })
			setImmediate(() => {
				if (!web.answer) return request.emit('error', Object.assign(new Error('ECONNREFUSED'), { code: 'ECONNREFUSED' }))
				const response = Object.assign(new Readable({ read() {} }), { statusCode: web.answer.status, complete: true })
				callback(response)
				response.push(web.answer.body)
				response.push(null)
			})
			return request
		},
	}
})

const host = 'notes.localhost'
let root: string
let hosts: string
let bin: string
let reports: string[]
const report = (line: string) => reports.push(line)

/** Puts executables named `tools` on an otherwise empty PATH. */
function tools(...names: string[]) {
	for (const name of names) writeFileSync(join(bin, name), '#!/bin/sh\nexit 1\n', { mode: 0o755 })
}
const all = ['qemu-system-x86_64', 'qemu-img', 'bzip2', 'ssh', 'ssh-keygen', 'ssh-keyscan']

/** Puts `tool` on PATH: it records its arguments, one per line, in `<tool>.args` beside it, prints `output` and exits with `status`. */
function fake(tool: string, output: string, status = 0) {
	const file = join(bin, tool)
	writeFileSync(file, `#!/bin/sh\nprintf '%s\\n' "$@" > '${file}.args'\nprintf '%s' '${output}'\nexit ${status}\n`, { mode: 0o755 })
	return () => existsSync(file + '.args') ? readFileSync(file + '.args', 'utf8').split('\n').slice(0, -1) : undefined
}

/** Writes a local host record for `name`, as kit host create does. */
function local(name: string, extra: object = {}) {
	const dir = join(hosts, name)
	mkdirSync(dir, { recursive: true, mode: 0o700 })
	rmSync(join(dir, 'host.json'), { force: true })
	writeFileSync(join(dir, 'host.json'), JSON.stringify({
		provider: 'local', release: 'hostimage-0123456789abcdef', ssh: { address: '127.0.0.1', port: 2222, identity: join(dir, 'id_ed25519') }, ...extra,
	}), { mode: 0o600 })
	return dir
}

beforeEach(() => {
	root = mkdtempSync(join(tmpdir(), 'ajo-local-'))
	hosts = join(root, 'config', 'ajo', 'hosts')
	bin = join(root, 'bin')
	mkdirSync(bin)
	reports = []
	vi.stubEnv('XDG_CONFIG_HOME', join(root, 'config'))
	vi.stubEnv('XDG_CACHE_HOME', join(root, 'cache'))
	vi.stubEnv('PATH', bin)
	Object.assign(machine, { kvm: true, listen: undefined })
	Object.assign(web, { answer: undefined, requests: [] })
})
afterEach(() => {
	vi.unstubAllEnvs()
	rmSync(root, { recursive: true, force: true })
})

describe('create, before anything is made', () => {
	it('needs QEMU and bzip2, then the OpenSSH client, then KVM', async () => {
		await expect(create(host, report)).rejects.toMatchObject({ code: 'qemu_missing', message: expect.stringContaining('qemu-system-x86_64, qemu-img, bzip2'), next: expect.stringContaining('apt install qemu-system-x86 qemu-utils bzip2') })
		tools('qemu-system-x86_64', 'qemu-img', 'bzip2')
		await expect(create(host, report)).rejects.toMatchObject({ code: 'local_unsupported', message: expect.stringContaining('ssh, ssh-keygen, ssh-keyscan') })
		tools('ssh', 'ssh-keygen', 'ssh-keyscan')
		machine.kvm = false
		await expect(create(host, report)).rejects.toMatchObject({ code: 'local_unsupported', message: expect.stringContaining('/dev/kvm') })
		expect(existsSync(hosts)).toBe(false)
	})

	it('refuses a second local host by name, pointing at the first', async () => {
		tools(...all)
		local('other.localhost')
		await expect(create(host, report)).rejects.toMatchObject({ code: 'local_host_exists', next: 'pnpm kit host delete other.localhost' })
		expect(existsSync(join(hosts, host))).toBe(false)
	})

	it('needs ports 80 and 443 of loopback, bindable without root, and prints the sysctl', async () => {
		tools(...all)
		for (const code of ['EACCES', 'EADDRINUSE']) {
			machine.listen = code
			const refusal = create(host, report)
			await expect(refusal).rejects.toMatchObject({ code: 'privileged_ports' })
			if (code === 'EACCES') await expect(refusal).rejects.toMatchObject({ next: expect.stringContaining('net.ipv4.ip_unprivileged_port_start=80') })
		}
		expect(existsSync(join(hosts, host))).toBe(false)
	})

	it('verifies the release before it makes the host directory', async () => {
		tools(...all)
		machine.listen = 'free'
		const bound = vi.fn(async () => new Response('', { status: 500 }))
		// This package pins no release key yet, so nothing is fetched and nothing is made.
		await expect(create(host, report, { fetch: bound as unknown as typeof globalThis.fetch })).rejects.toMatchObject({ code: 'image_unverified' })
		expect(bound).not.toHaveBeenCalled()
		expect(existsSync(join(hosts, host))).toBe(false)
	})
})

describe('record', () => {
	it('reads only the exact local record, private to this user', () => {
		const dir = local(host)
		expect(record(dir)).toMatchObject({ provider: 'local', ssh: { port: 2222 } })
		expect(record(join(hosts, 'missing.localhost'))).toBeUndefined()
		chmodSync(join(dir, 'host.json'), 0o644)
		expect(() => record(dir)).toThrow(expect.objectContaining({ code: 'host_unknown' }))
		for (const extra of [{ token: 'x' }, { provider: 'digitalocean' }, { ssh: { address: '127.0.0.1', port: 2222, identity: '/tmp/key' } }, { release: '../x' }]) {
			local(host, extra)
			expect(() => record(dir)).toThrow(expect.objectContaining({ code: 'host_unknown' }))
		}
	})
})

describe('remove', () => {
	it('stops the QEMU its pid file names on its own disk, then deletes the directory', async () => {
		const dir = local(host)
		// Stands in for QEMU: its command line names the host's disk.
		const qemu = spawn(process.execPath, ['-e', 'setInterval(() => {}, 1000)', join(dir, 'disk.qcow2')], { stdio: 'ignore' })
		const exited = new Promise(done => qemu.once('exit', (_, signal) => done(signal)))
		writeFileSync(join(dir, 'qemu.pid'), String(qemu.pid))
		await remove(dir)
		expect(await exited).toBe('SIGKILL')
		expect(existsSync(dir)).toBe(false)
	})

	it('never signals a process that does not run this disk', async () => {
		const dir = local(host)
		const other = spawn(process.execPath, ['-e', 'setInterval(() => {}, 1000)'], { stdio: 'ignore' })
		writeFileSync(join(dir, 'qemu.pid'), String(other.pid))
		await remove(dir)
		expect(other.exitCode).toBeNull()
		expect(other.kill()).toBe(true)
		expect(existsSync(dir)).toBe(false)
	})
})

describe('pin', () => {
	const key = '[127.0.0.1]:2222 ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIA'
	const fingerprint = 'SHA256:' + 'k'.repeat(43)
	const listed = `ssh-ed25519 ${fingerprint}\n`

	it('pins the key the SSH port presents when it has the fingerprint the host lists over HTTPS', () => {
		const dir = local(host)
		const scanned = fake('ssh-keyscan', key + '\n')
		fake('ssh-keygen', `256 ${fingerprint} no comment (ED25519)\n`)
		expect(pin(host, listed, 2222, join(dir, 'known_hosts'))).toBe(fingerprint)
		expect(scanned()).toEqual(['-p', '2222', '-t', 'ed25519', '127.0.0.1'])
		expect(readFileSync(join(dir, 'known_hosts'), 'utf8')).toBe(key + '\n')
	})

	it('refuses a key with another fingerprint and writes nothing', () => {
		const dir = local(host)
		fake('ssh-keyscan', key + '\n')
		fake('ssh-keygen', `256 SHA256:${'m'.repeat(43)} no comment (ED25519)\n`)
		expect(() => pin(host, listed, 2222, join(dir, 'known_hosts'))).toThrow(expect.objectContaining({ code: 'host_key_untrusted', message: expect.stringContaining('is not the one') }))
		expect(existsSync(join(dir, 'known_hosts'))).toBe(false)
	})

	it('waits while the port presents no key', () => {
		const dir = local(host)
		fake('ssh-keyscan', '', 1)
		fake('ssh-keygen', `256 ${fingerprint} no comment (ED25519)\n`)
		expect(pin(host, listed, 2222, join(dir, 'known_hosts'))).toBeUndefined()
		expect(existsSync(join(dir, 'known_hosts'))).toBe(false)
	})

	it('refuses a list that is not exactly one ed25519 fingerprint, before scanning', () => {
		const dir = local(host)
		const scanned = fake('ssh-keyscan', key + '\n')
		fake('ssh-keygen', `256 ${fingerprint} no comment (ED25519)\n`)
		for (const bad of ['', listed + listed, `ssh-rsa ${fingerprint}\n`, `ssh-ed25519 ${fingerprint}`, `ssh-ed25519 SHA256:${'k'.repeat(42)}\n`, `ssh-ed25519 ${fingerprint} x\n`]) {
			expect(() => pin(host, bad, 2222, join(dir, 'known_hosts'))).toThrow(expect.objectContaining({ code: 'host_key_untrusted', message: expect.stringContaining('does not list one SSH key') }))
		}
		expect(scanned()).toBeUndefined()
		expect(existsSync(join(dir, 'known_hosts'))).toBe(false)
	})
})

describe('claim', () => {
	const path = '/claim/ajoinv_0123456789abcdef'
	const page = (invite: object | null) => ({ status: 200, body: JSON.stringify({ data: [{}, { invite }], head: {} }) })
	const ssh = () => ({ address: '127.0.0.1' as const, port: 2222, identity: join(hosts, host, 'id_ed25519') })
	const known = () => join(hosts, host, 'known_hosts')

	it('reads the last invitation over SSH with no SSH configuration file, only the host identity and the pinned key', async () => {
		local(host)
		const args = fake('ssh', path + '\n')
		web.answer = page({ role: 'owner', name: '' })
		expect(await claim(host, ssh(), known(), 'pem')).toBe(`https://${host}${path}`)
		expect(args()!.slice(0, 4)).toEqual(['-F', 'none', '-i', ssh().identity])
		expect(args()).toEqual(expect.arrayContaining(['IdentitiesOnly=yes', `UserKnownHostsFile=${known()}`, 'GlobalKnownHostsFile=/dev/null', 'StrictHostKeyChecking=yes', 'ajo-ops@127.0.0.1']))
		expect(web.requests).toEqual([expect.objectContaining({ host, path, ca: 'pem', headers: { accept: 'application/json' } })])
	})

	it('gives no link once the admin no longer presents the invitation: claimed or expired', async () => {
		local(host)
		fake('ssh', path + '\n')
		web.answer = page(null)
		expect(await claim(host, ssh(), known(), 'pem')).toBeNull()
		web.answer = { status: 404, body: 'Not Found' }
		expect(await claim(host, ssh(), known(), 'pem')).toBeNull()
	})

	it('gives no link when the log holds no invitation, or a line that is not a claim path', async () => {
		local(host)
		web.answer = page({ role: 'owner', name: '' })
		for (const line of ['', '/claim/short', '/claim/ajoinv_0123456789abcdef/../../login', '/login', `${path} x`, `https://evil.example${path}`]) {
			fake('ssh', line + '\n')
			expect(await claim(host, ssh(), known(), 'pem')).toBeNull()
		}
		expect(web.requests).toEqual([])
	})

	it('waits while SSH or the admin does not answer', async () => {
		local(host)
		fake('ssh', '', 255)
		web.answer = page({ role: 'owner', name: '' })
		expect(await claim(host, ssh(), known(), 'pem')).toBeUndefined()
		fake('ssh', path + '\n')
		web.answer = undefined
		expect(await claim(host, ssh(), known(), 'pem')).toBeUndefined()
		web.answer = { status: 502, body: 'Bad Gateway' }
		expect(await claim(host, ssh(), known(), 'pem')).toBeUndefined()
	})
})

describe('metadata', () => {
	const program = fileURLToPath(new URL('../src/host/local.ts', import.meta.url))

	/** One guest request to the metadata process, run as QEMU's guestfwd runs it: the connection on descriptor 0. */
	async function ask(line: string) {
		const server = createServer(socket => {
			spawn(process.execPath, ['--no-warnings', program, 'metadata', host], { stdio: [socket, socket, 'inherit'] })
		})
		await new Promise<void>(done => server.listen(0, '127.0.0.1', done))
		try {
			return await new Promise<string>((done, fail) => {
				const client = connect((server.address() as AddressInfo).port, '127.0.0.1', () => client.write(line + '\r\nHost: 169.254.169.254\r\n\r\n'))
				let text = ''
				client.setEncoding('utf8').on('data', chunk => { text += chunk }).on('end', () => done(text)).on('error', fail)
			})
		} finally { server.close() }
	}

	it('serves hostname, the host key and user-data naming the local ACME directory and root', async () => {
		const dir = local(host)
		writeFileSync(join(dir, 'id_ed25519.pub'), 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIA notes.localhost\n', { mode: 0o644 })
		mkdirSync(join(root, 'config', 'ajo', 'ca'), { mode: 0o700 })
		const pem = '-----BEGIN CERTIFICATE-----\nMIIB\n-----END CERTIFICATE-----\n'
		writeFileSync(join(root, 'config', 'ajo', 'ca', 'root.pem'), pem, { mode: 0o644 })

		expect(await ask('GET /metadata/v1/hostname HTTP/1.1')).toMatch(/^HTTP\/1\.0 200 OK\r\n[^]*\r\n\r\nnotes\.localhost$/)
		expect((await ask('GET /metadata/v1/public-keys HTTP/1.1')).split('\r\n\r\n')[1]).toBe(readFileSync(join(dir, 'id_ed25519.pub'), 'utf8'))
		expect((await ask('GET /metadata/v1/user-data HTTP/1.1')).split('\r\n\r\n')[1]).toBe(`acme_directory ${directory}\n${pem}`)
		expect(await ask('GET /metadata/v1/id HTTP/1.1')).toMatch(/^HTTP\/1\.0 404 Not Found\r\n/)
		expect(await ask('POST /metadata/v1/hostname HTTP/1.1')).toMatch(/^HTTP\/1\.0 404 Not Found\r\n/)
	})
})
