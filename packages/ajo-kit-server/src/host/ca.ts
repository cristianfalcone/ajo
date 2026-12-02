import { createHash, createPrivateKey, createPublicKey, generateKeyPairSync, randomBytes, sign, verify, X509Certificate, type KeyObject } from 'node:crypto'
import { closeSync, constants, fstatSync, lstatSync, mkdirSync, mkdtempSync, openSync, readFileSync, renameSync, rmSync, writeFileSync } from 'node:fs'
import type { LookupFunction } from 'node:net'
import { homedir } from 'node:os'
import { dirname, isAbsolute, join } from 'node:path'
import { failure } from '../upload.ts'

// The local CA: one root per machine that may only sign names under
// `localhost` and the responder's address (RFC 5280 name constraints, checked
// by Node, OpenSSL, Chrome and Firefox), and the few DER structures its ACME
// responder writes and reads.

/**
 * The guest reaches the local ACME responder at this address, on port 443, the
 * address its metadata already uses. The root permits exactly this IPv4
 * address: changing it means a new root, trusted again in every browser.
 */
export const address = '169.254.169.254'

/** The machine's local root: its key never leaves `~/.config/ajo/ca/`. */
export interface Root {
	key: KeyObject
	/** The certificate, PEM, as a browser imports it and as `ca` takes it. */
	pem: string
	/** The DER subject, which every leaf names as issuer. */
	subject: Buffer
	keyId: Buffer
}

/** `$XDG_CONFIG_HOME/ajo` when that is an absolute path, else `~/.config/ajo`. */
export function config() {
	const base = process.env.XDG_CONFIG_HOME
	return join(base && isAbsolute(base) ? base : join(homedir(), '.config'), 'ajo')
}

// DER writing.
function length(n: number) {
	if (n < 0x80) return Buffer.from([n])
	const size = n > 0xffff ? 3 : n > 0xff ? 2 : 1
	const out = Buffer.alloc(1 + size, 0x80 | size)
	out.writeUIntBE(n, 1, size)
	return out
}
const tlv = (tag: number, ...parts: Buffer[]) => {
	const body = Buffer.concat(parts)
	return Buffer.concat([Buffer.from([tag]), length(body.length), body])
}
const seq = (...parts: Buffer[]) => tlv(0x30, ...parts)
const yes = Buffer.from([0x01, 0x01, 0xff])
const octets = (bytes: Buffer) => tlv(0x04, bytes)
const bits = (bytes: Buffer, unused = 0) => tlv(0x03, Buffer.from([unused]), bytes)
function oid(text: string) {
	const [a, b, ...rest] = text.split('.').map(Number)
	const out = [40 * a + b]
	for (const n of rest) {
		const chunk = [n & 0x7f]
		for (let v = n >>> 7; v; v >>>= 7) chunk.unshift(0x80 | (v & 0x7f))
		out.push(...chunk)
	}
	return tlv(0x06, Buffer.from(out))
}
function time(date: Date) {
	const text = date.toISOString().replace(/[-:T]/g, '').slice(0, 14) + 'Z'
	return date.getUTCFullYear() < 2050 ? tlv(0x17, Buffer.from(text.slice(2))) : tlv(0x18, Buffer.from(text))
}
const extension = (id: string, critical: boolean, value: Buffer) => seq(oid(id), critical ? yes : Buffer.alloc(0), octets(value))
const ecdsaSha256 = seq(oid('1.2.840.10045.4.3.2'))
const ipv4 = /^(?:(?:25[0-5]|2[0-4]\d|1?\d?\d)\.){3}(?:25[0-5]|2[0-4]\d|1?\d?\d)$/
const octetsOf = (ip: string) => Buffer.from(ip.split('.').map(Number))
/** A dNSName, or an iPAddress for a dotted IPv4 address. */
const general = (name: string) => ipv4.test(name) ? tlv(0x87, octetsOf(name)) : tlv(0x82, Buffer.from(name, 'ascii'))

function certificate(issuer: Buffer, subject: Buffer, spki: Buffer, key: KeyObject, days: number, extensions: Buffer[]) {
	const now = Date.now()
	// Positive and minimally encoded, never zero: 126 random bits under a 01 prefix.
	const serial = randomBytes(16)
	serial[0] = (serial[0] & 0x7f) | 0x40
	const tbs = seq(tlv(0xa0, tlv(0x02, Buffer.from([2]))), tlv(0x02, serial), ecdsaSha256, issuer,
		seq(time(new Date(now - 60e3)), time(new Date(now + days * 864e5))), subject, spki, tlv(0xa3, seq(...extensions)))
	return seq(tbs, ecdsaSha256, bits(sign('sha256', tbs, { key, dsaEncoding: 'der' })))
}

// DER reading, only as far as a certificate and a PKCS#10 request need.
interface Node { tag: number; start: number; body: number; end: number }
function read(der: Buffer, at: number, end = der.length): Node {
	if (at + 2 > end) throw new Error('truncated DER')
	let size = der[at + 1], head = 2
	if (size & 0x80) {
		const count = size & 0x7f
		if (count < 1 || count > 3 || at + 2 + count > end) throw new Error('DER length')
		size = der.readUIntBE(at + 2, count)
		head += count
	}
	if (at + head + size > end) throw new Error('truncated DER')
	return { tag: der[at], start: at, body: at + head, end: at + head + size }
}
function children(der: Buffer, node: Node, ...tags: number[]) {
	const out: Node[] = []
	for (let at = node.body; at < node.end; at = out[out.length - 1].end) out.push(read(der, at, node.end))
	tags.forEach((tag, i) => { if (out[i]?.tag !== tag) throw new Error('unexpected DER') })
	return out
}
const bytes = (der: Buffer, node: Node) => der.subarray(node.start, node.end)
const keyIdOf = (spki: Buffer) => {
	const [, key] = children(spki, read(spki, 0), 0x30, 0x03)
	return createHash('sha1').update(spki.subarray(key.body + 1, key.end)).digest()
}

/** A certificate or other DER structure as PEM. */
export const pem = (der: Buffer, label = 'CERTIFICATE') =>
	`-----BEGIN ${label}-----\n${der.toString('base64').match(/.{1,64}/g)!.join('\n')}\n-----END ${label}-----\n`

/** Reads a file of this user, not a link, that nobody else can write, and that others cannot read when `secret`. */
export function owned(path: string, secret: boolean) {
	const fd = openSync(path, constants.O_RDONLY | constants.O_NOFOLLOW)
	try {
		const stat = fstatSync(fd)
		if (!stat.isFile() || stat.uid !== process.getuid!() || stat.mode & (secret ? 0o077 : 0o022) || stat.size > 65536) {
			throw new Error(`${path} must be a file of yours that others cannot ${secret ? 'read' : 'write'}`)
		}
		return readFileSync(fd, 'utf8')
	} finally { closeSync(fd) }
}

/**
 * Refuses `directory` unless it is a directory of this user, not a link, that
 * nobody else can enter (mode 700); a missing one throws ENOENT.
 */
export function secluded(directory: string) {
	const stat = lstatSync(directory)
	if (!stat.isDirectory() || stat.uid !== process.getuid!() || stat.mode & 0o077) {
		throw failure('credential_missing', `${directory} must be a directory of yours, not a link, mode 700`, `chmod 700 ${directory}`)
	}
}

function load(directory: string): Root {
	secluded(directory)
	const key = createPrivateKey(owned(join(directory, 'root.key'), true))
	const text = owned(join(directory, 'root.pem'), false)
	const cert = new X509Certificate(text)
	if (!cert.ca || !cert.checkPrivateKey(key)) throw new Error(`${directory} does not hold a root and its key`)
	const der = cert.raw
	const [tbs] = children(der, read(der, 0), 0x30)
	const fields = children(der, tbs, 0xa0, 0x02, 0x30, 0x30, 0x30, 0x30, 0x30)
	return { key, pem: text, subject: bytes(der, fields[5]), keyId: keyIdOf(bytes(der, fields[6])) }
}

/**
 * The machine's root in `directory` (`~/.config/ajo/ca`), created on first use:
 * ECDSA P-256, ten years, allowed to sign only names under `localhost` and the
 * responder's address. The key file is 0600 in a 0700 directory of this user;
 * anything else is refused.
 */
export function root(directory: string): Root {
	try { return load(directory) } catch (error) {
		if ((error as NodeJS.ErrnoException).code !== 'ENOENT') throw error
	}
	mkdirSync(dirname(directory), { recursive: true, mode: 0o700 })
	const temp = mkdtempSync(directory + '.')
	try {
		const { privateKey, publicKey } = generateKeyPairSync('ec', { namedCurve: 'P-256' })
		const spki = publicKey.export({ type: 'spki', format: 'der' })
		const keyId = keyIdOf(spki)
		const subject = seq(tlv(0x31, seq(oid('2.5.4.3'), tlv(0x0c, Buffer.from('Ajo local root ' + keyId.subarray(0, 4).toString('hex'))))))
		const permitted = [tlv(0x82, Buffer.from('localhost')), tlv(0x87, octetsOf(address), Buffer.from([255, 255, 255, 255]))]
		const der = certificate(subject, subject, spki, privateKey, 3650, [
			extension('2.5.29.19', true, seq(yes, tlv(0x02, Buffer.from([0])))),
			extension('2.5.29.15', true, bits(Buffer.from([0x06]), 1)),
			extension('2.5.29.30', true, seq(tlv(0xa0, ...permitted.map(name => seq(name))))),
			extension('2.5.29.14', false, octets(keyId))])
		writeFileSync(join(temp, 'root.key'), privateKey.export({ type: 'pkcs8', format: 'pem' }), { mode: 0o600 })
		writeFileSync(join(temp, 'root.pem'), pem(der), { mode: 0o644 })
		// All or nothing: a directory rename never replaces a root another process made first.
		renameSync(temp, directory)
	} catch (error) {
		rmSync(temp, { recursive: true, force: true })
		if (!['EEXIST', 'ENOTEMPTY'].includes((error as NodeJS.ErrnoException).code!)) throw error
	}
	return load(directory)
}

/** A server certificate for `names` (DNS names, or IPv4 addresses) on the DER public key `spki`: empty subject, critical SAN. */
export function issue(root: Root, spki: Buffer, names: string[], days: number) {
	return certificate(root.subject, seq(), spki, root.key, days, [
		extension('2.5.29.19', true, seq()),
		extension('2.5.29.15', true, bits(Buffer.from([0x80]), 7)),
		extension('2.5.29.37', false, seq(oid('1.3.6.1.5.5.7.3.1'))),
		extension('2.5.29.17', true, seq(...names.map(general))),
		extension('2.5.29.35', false, seq(tlv(0x80, root.keyId)))])
}

const SAN = oid('2.5.29.17').toString('hex')
const EXTENSION_REQUEST = oid('1.2.840.113549.1.9.14').toString('hex')
const SIGNATURES = [seq(oid('1.2.840.10045.4.3.2')), seq(oid('1.2.840.113549.1.1.11'), Buffer.from([5, 0])), seq(oid('1.2.840.113549.1.1.11'))]
	.map(algorithm => algorithm.toString('hex'))

/**
 * Checks a PKCS#10 request's SHA-256 signature and returns its public key (DER
 * SPKI) and SAN DNS names. Keys are RSA of 2048 to 4096 bits or ECDSA P-256 or
 * P-384; any other SAN entry is refused.
 */
export function readRequest(csr: Buffer) {
	const top = read(csr, 0)
	if (top.end !== csr.length) throw new Error('trailing data')
	const [info, algorithm, signature] = children(csr, top, 0x30, 0x30, 0x03)
	const [, , spkiNode, attributes] = children(csr, info, 0x02, 0x30, 0x30, 0xa0)
	const spki = Buffer.from(bytes(csr, spkiNode))
	if (!SIGNATURES.includes(bytes(csr, algorithm).toString('hex'))) throw new Error('signature algorithm')
	const key = createPublicKey({ key: spki, format: 'der', type: 'spki' })
	const details = key.asymmetricKeyDetails!
	if (!(key.asymmetricKeyType === 'rsa' && details.modulusLength! >= 2048 && details.modulusLength! <= 4096)
		&& !(key.asymmetricKeyType === 'ec' && ['prime256v1', 'secp384r1'].includes(details.namedCurve!))) throw new Error('key type')
	if (csr[signature.body] !== 0 || !verify('sha256', bytes(csr, info), key, csr.subarray(signature.body + 1, signature.end))) throw new Error('bad CSR signature')
	const names: string[] = []
	for (const attribute of children(csr, attributes)) {
		const [type, values] = children(csr, attribute, 0x06, 0x31)
		if (bytes(csr, type).toString('hex') !== EXTENSION_REQUEST) continue
		for (const entry of children(csr, children(csr, values, 0x30)[0])) {
			const [id, ...rest] = children(csr, entry, 0x06)
			if (bytes(csr, id).toString('hex') !== SAN) continue
			const value = rest[rest.length - 1]
			if (value?.tag !== 0x04) throw new Error('SAN value')
			const list = read(csr, value.body, value.end)
			if (list.tag !== 0x30 || list.end !== value.end) throw new Error('SAN value')
			for (const name of children(csr, list)) {
				if (name.tag !== 0x82) throw new Error('only DNS names')
				names.push(csr.subarray(name.body, name.end).toString('latin1'))
			}
		}
	}
	return { spki, names }
}

/**
 * Resolves `localhost` and every `*.localhost` name to 127.0.0.1 and nothing
 * else: with the root as `ca`, the `lookup` of kit-server's own HTTPS requests
 * to a local host, since a system resolver may not answer `.localhost`.
 */
export const lookup: LookupFunction = (hostname, options, callback) => {
	if (hostname !== 'localhost' && !hostname.endsWith('.localhost')) {
		callback(Object.assign(new Error('getaddrinfo ENOTFOUND ' + hostname), { code: 'ENOTFOUND', hostname }), '', 4)
	} else if (options.all) callback(null, [{ address: '127.0.0.1', family: 4 }])
	else callback(null, '127.0.0.1', 4)
}
