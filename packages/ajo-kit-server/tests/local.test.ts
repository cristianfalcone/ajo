import { spawn } from 'node:child_process'
import { generateKeyPairSync } from 'node:crypto'
import { EventEmitter } from 'node:events'
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, symlinkSync, writeFileSync } from 'node:fs'
import { createServer as serve } from 'node:https'
import { connect, createServer, type AddressInfo } from 'node:net'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { directory } from '../src/host/acme.ts'
import * as ca from '../src/host/ca.ts'
import { create, record, remove } from '../src/host/local.ts'
import { https } from '../src/host/ready.ts'

/**
 * This machine's /dev/kvm and ports decide nothing here: `kvm` says whether KVM
 * is usable, `listen` fails a bind with a code, or binds anything when `free`,
 * and `https` is the loopback port HTTPS requests go to instead of 443.
 */
const machine = vi.hoisted(() => ({ kvm: true, listen: undefined as string | undefined, https: undefined as number | undefined }))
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
vi.mock('node:https', async importOriginal => {
	const original = await importOriginal<typeof import('node:https')>()
	return { ...original, get: (options: object, callback: any) => original.get({ ...options, port: machine.https }, callback) }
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
	Object.assign(machine, { kvm: true, listen: undefined, https: undefined })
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

	it('refuses a directory with no record that holds a disk or a pinned key, before booting or pinning', async () => {
		tools(...all)
		machine.listen = 'free'
		const dir = join(hosts, host)
		mkdirSync(dir, { recursive: true, mode: 0o700 })
		for (const file of ['known_hosts', 'disk.qcow2']) {
			writeFileSync(join(dir, file), 'left\n', { mode: 0o600 })
			await expect(create(host, report)).rejects.toMatchObject({ code: 'host_unknown', message: expect.stringContaining(`holds ${file}`), next: `Remove ${dir}, then pnpm kit host create again` })
			expect(readFileSync(join(dir, file), 'utf8')).toBe('left\n')
			rmSync(join(dir, file))
		}
		// The SSH identity a failed create made is kept and used again.
		writeFileSync(join(dir, 'id_ed25519'), 'key\n', { mode: 0o600 })
		const bound = vi.fn(async () => new Response('', { status: 500 }))
		await expect(create(host, report, { fetch: bound as unknown as typeof globalThis.fetch })).rejects.toMatchObject({ code: 'provider_failed' })
		expect(existsSync(join(dir, 'host.json'))).toBe(false)
	})

	it('verifies the release before it makes the host directory', async () => {
		tools(...all)
		machine.listen = 'free'
		const bound = vi.fn(async () => new Response('', { status: 500 }))
		// The release fails at its first request, so nothing is made.
		await expect(create(host, report, { fetch: bound as unknown as typeof globalThis.fetch })).rejects.toMatchObject({ code: 'provider_failed' })
		expect(bound).toHaveBeenCalledTimes(1)
		expect(existsSync(join(hosts, host))).toBe(false)
	})

	it('refuses a host directory others can enter, or a link, before it reads or writes anything there', async () => {
		tools(...all)
		machine.listen = 'free'
		const dir = join(hosts, host)
		// As a token recipe's mkdir -p leaves it.
		mkdirSync(join(dir, 'tokens'), { recursive: true })
		chmodSync(dir, 0o755)
		await expect(create(host, report)).rejects.toMatchObject({ code: 'credential_missing', next: `chmod 700 ${dir}` })
		expect(readdirSync(dir)).toEqual(['tokens'])
		chmodSync(dir, 0o700)
		// Past the check, create goes on to fetch the release.
		const bound = vi.fn(async () => new Response('', { status: 500 }))
		await expect(create(host, report, { fetch: bound as unknown as typeof globalThis.fetch })).rejects.toMatchObject({ code: 'provider_failed' })
		rmSync(dir, { recursive: true })
		mkdirSync(join(root, 'elsewhere'), { mode: 0o700 })
		symlinkSync(join(root, 'elsewhere'), dir)
		await expect(create(host, report)).rejects.toMatchObject({ code: 'credential_missing', next: `chmod 700 ${dir}` })
		expect(readdirSync(join(root, 'elsewhere'))).toEqual([])
	})
})

describe('create, on a running host', () => {
	it('stops with the next step when its certificate is not from the current root, and waits on an expired one', async () => {
		tools(...all)
		const dir = local(host)
		// Stands in for QEMU: its command line names the host's disk.
		const qemu = spawn(process.execPath, ['-e', 'setInterval(() => {}, 1000)', join(dir, 'disk.qcow2')], { stdio: 'ignore' })
		writeFileSync(join(dir, 'qemu.pid'), String(qemu.pid))
		const current = ca.root(join(root, 'config', 'ajo', 'ca'))
		const other = ca.root(join(root, 'other'))
		const { privateKey, publicKey } = generateKeyPairSync('ec', { namedCurve: 'P-256' })
		const spki = publicKey.export({ type: 'spki', format: 'der' })
		const leaf = (authority: ca.Root, days: number) => ({ key: privateKey.export({ type: 'pkcs8', format: 'pem' }), cert: ca.pem(ca.issue(authority, spki, [host], days)) + authority.pem })
		const server = serve(leaf(other, 7), (_, response) => response.end('ok'))
		await new Promise<void>(done => server.listen(0, '127.0.0.1', done))
		machine.https = (server.address() as AddressInfo).port
		try {
			expect(await https(host, '/', { ca: other.pem, lookup: ca.lookup })).toMatchObject({ status: 200, body: 'ok' })
			expect(await https(host, '/', { lookup: ca.lookup })).toBeUndefined()
			await expect(create(host, report)).rejects.toMatchObject({ code: 'host_unreachable', message: expect.stringContaining('SELF_SIGNED_CERT_IN_CHAIN'), next: `pnpm kit host delete ${host}, then create it again` })
			expect(existsSync(join(dir, 'known_hosts'))).toBe(false)
			server.setSecureContext(leaf(current, -1))
			expect(await https(host, '/', { ca: current.pem, lookup: ca.lookup })).toBeUndefined()
		} finally {
			server.close()
			qemu.kill()
		}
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
