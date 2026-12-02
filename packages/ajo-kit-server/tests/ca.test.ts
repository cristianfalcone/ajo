import { createPublicKey, generateKeyPairSync, X509Certificate } from 'node:crypto'
import { spawnSync } from 'node:child_process'
import { chmodSync, mkdtempSync, renameSync, rmSync, statSync, symlinkSync, writeFileSync } from 'node:fs'
import { get } from 'node:https'
import type { AddressInfo } from 'node:net'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { checkServerIdentity, connect, createServer } from 'node:tls'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { address, issue, lookup, pem, readRequest, root, type Root } from '../src/host/ca.ts'
import { request } from './request.ts'

// The serial test makes the random source start 00 70, where a naive INTEGER is not minimal DER.
const forced = vi.hoisted(() => ({ serial: false }))
vi.mock('node:crypto', async original => {
	const crypto = await original<typeof import('node:crypto')>()
	const randomBytes = (size: number) => forced.serial && size === 16 ? Buffer.from([0x00, 0x70, ...crypto.randomBytes(14)]) : crypto.randomBytes(size)
	return { ...crypto, default: { ...crypto, randomBytes }, randomBytes }
})

let dir: string
beforeEach(() => { dir = mkdtempSync(join(tmpdir(), 'ajo-ca-')) })
afterEach(() => rmSync(dir, { recursive: true, force: true }))

/** Serves a leaf for `name` and connects trusting only the root: true, or the TLS error. */
async function trusted(ca: Root, name: string) {
	const { privateKey, publicKey } = generateKeyPairSync('ec', { namedCurve: 'P-256' })
	const cert = pem(issue(ca, publicKey.export({ type: 'spki', format: 'der' }), [name], 7))
	const server = createServer({ key: privateKey.export({ type: 'pkcs8', format: 'pem' }), cert }, socket => socket.end())
	await new Promise<void>(done => server.listen(0, '127.0.0.1', done))
	try {
		return await new Promise<true | string>(done => {
			const socket = connect({ host: '127.0.0.1', port: (server.address() as AddressInfo).port, ca: ca.pem,
				servername: /^[\d.]+$/.test(name) ? undefined : name, checkServerIdentity: (_, peer) => checkServerIdentity(name, peer) })
			socket.on('secureConnect', () => { socket.destroy(); done(true) })
			socket.on('error', error => done(error.message))
		})
	} finally { server.close() }
}

describe('root', () => {
	it('is made once, private to this user, and reloaded', () => {
		const ca = join(dir, 'ajo', 'ca')
		const first = root(ca)
		expect(statSync(ca).mode & 0o777).toBe(0o700)
		expect(statSync(join(ca, 'root.key')).mode & 0o777).toBe(0o600)
		expect(root(ca).pem).toBe(first.pem)
		const cert = new X509Certificate(first.pem)
		expect(cert.ca).toBe(true)
		expect(cert.subject).toMatch(/^CN=Ajo local root [0-9a-f]{8}$/)
		expect(cert.verify(cert.publicKey)).toBe(true)
	})

	it('signs only names under localhost and the responder address', async () => {
		const ca = root(join(dir, 'ca'))
		for (const name of ['notes.localhost', 'app.notes.localhost', address]) expect(await trusted(ca, name), name).toBe(true)
		for (const name of ['example.com', 'localhost.example.com', '127.0.0.1', '192.0.2.1']) {
			expect(await trusted(ca, name), name).toBe('permitted subtree violation')
		}
	})

	it('refuses a key others can read, a directory others can enter and a linked key', () => {
		const ca = join(dir, 'ca')
		root(ca)
		chmodSync(join(ca, 'root.key'), 0o640)
		expect(() => root(ca)).toThrow(/root.key must be a file of yours that others cannot read/)
		chmodSync(join(ca, 'root.key'), 0o600)
		chmodSync(ca, 0o755)
		expect(() => root(ca)).toThrow(/mode 700/)
		chmodSync(ca, 0o700)
		renameSync(join(ca, 'root.key'), join(dir, 'moved.key'))
		symlinkSync(join(dir, 'moved.key'), join(ca, 'root.key'))
		expect(() => root(ca)).toThrow(/ELOOP/)
	})

	it('writes a positive, minimal serial even when the random bytes start 00 70', () => {
		const { publicKey } = generateKeyPairSync('ec', { namedCurve: 'P-256' })
		forced.serial = true
		let ca, leaf
		try {
			ca = root(join(dir, 'ca'))
			leaf = issue(ca, publicKey.export({ type: 'spki', format: 'der' }), ['notes.localhost'], 7)
		} finally { forced.serial = false }
		expect(new X509Certificate(ca.pem).serialNumber).toMatch(/^4070/)
		expect(new X509Certificate(leaf).serialNumber).toMatch(/^4070/)
	})
})

describe('issue', () => {
	it('writes a server leaf with an empty subject and a critical SAN', () => {
		const ca = root(join(dir, 'ca'))
		const { publicKey } = generateKeyPairSync('ec', { namedCurve: 'P-256' })
		const der = issue(ca, publicKey.export({ type: 'spki', format: 'der' }), ['a.notes.localhost', address], 7)
		const leaf = new X509Certificate(der)
		expect(leaf.subject ?? '').toBe('')
		expect(leaf.subjectAltName).toBe(`DNS:a.notes.localhost, IP Address:${address}`)
		expect(leaf.ca).toBe(false)
		expect(leaf.checkIssued(new X509Certificate(ca.pem))).toBe(true)
		expect(leaf.verify(createPublicKey(ca.key))).toBe(true)
		expect(Date.parse(leaf.validTo) - Date.now()).toBeGreaterThan(7 * 864e5 - 60e3)
		writeFileSync(join(dir, 'root.pem'), ca.pem)
		writeFileSync(join(dir, 'leaf.pem'), pem(der))
		const verified = spawnSync('openssl', ['verify', '-x509_strict', '-purpose', 'sslserver', '-CAfile', join(dir, 'root.pem'), join(dir, 'leaf.pem')], { encoding: 'utf8' })
		expect(verified.stdout + verified.stderr).toBe(join(dir, 'leaf.pem') + ': OK\n')
	})
})

describe('readRequest', () => {
	it('returns the key and DNS names of an RSA or ECDSA request', () => {
		const rsa = readRequest(request(dir, 'DNS:notes.localhost,DNS:a.notes.localhost'))
		expect(rsa.names).toEqual(['notes.localhost', 'a.notes.localhost'])
		expect(createPublicKey({ key: rsa.spki, format: 'der', type: 'spki' }).asymmetricKeyType).toBe('rsa')
		const ec = readRequest(request(dir, 'DNS:notes.localhost', ['-newkey', 'ec', '-pkeyopt', 'ec_paramgen_curve:P-384']))
		expect(ec.names).toEqual(['notes.localhost'])
	})

	it('refuses a changed request, an IP name, a weak key and trailing bytes', () => {
		const csr = request(dir, 'DNS:notes.localhost')
		const changed = Buffer.from(csr)
		changed[changed.indexOf('notes.localhost')] ^= 1
		expect(() => readRequest(changed)).toThrow('bad CSR signature')
		expect(() => readRequest(Buffer.concat([csr, Buffer.from([0])]))).toThrow('trailing data')
		expect(() => readRequest(request(dir, 'IP:127.0.0.1'))).toThrow('only DNS names')
		expect(() => readRequest(request(dir, 'DNS:notes.localhost', ['-newkey', 'rsa:1024']))).toThrow('key type')
		expect(() => readRequest(csr.subarray(0, 40))).toThrow()
	})
})

describe('lookup', () => {
	it('answers localhost names with loopback and nothing else', async () => {
		const ask = (name: string, all = false) => new Promise((done, fail) =>
			lookup(name, { all }, (error, address) => error ? fail(error) : done(address)))
		await expect(ask('notes.localhost')).resolves.toBe('127.0.0.1')
		await expect(ask('app.notes.localhost', true)).resolves.toEqual([{ address: '127.0.0.1', family: 4 }])
		await expect(ask('localhost.example.com')).rejects.toMatchObject({ code: 'ENOTFOUND' })
	})

	it('lets kit-server reach a local host over HTTPS with the root as ca', async () => {
		const ca = root(join(dir, 'ca'))
		const { privateKey, publicKey } = generateKeyPairSync('ec', { namedCurve: 'P-256' })
		const cert = pem(issue(ca, publicKey.export({ type: 'spki', format: 'der' }), ['notes.localhost'], 7))
		const server = createServer({ key: privateKey.export({ type: 'pkcs8', format: 'pem' }), cert },
			socket => socket.end('HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok'))
		await new Promise<void>(done => server.listen(0, '127.0.0.1', done))
		try {
			const port = (server.address() as AddressInfo).port
			const status = await new Promise(done => get(`https://notes.localhost:${port}/`, { ca: ca.pem, lookup, agent: false }, response => {
				response.resume()
				done(response.statusCode)
			}).on('error', error => done(error.message)))
			expect(status).toBe(200)
		} finally { server.close() }
	})
})
