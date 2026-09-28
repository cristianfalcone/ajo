import { createHash, createPublicKey, generateKeyPairSync, randomBytes, verify } from 'node:crypto'
import { mkdirSync, readdirSync, realpathSync, renameSync, rmSync, unlinkSync, writeFileSync } from 'node:fs'
import { createServer, request as get, type IncomingMessage, type ServerResponse } from 'node:http'
import { Socket } from 'node:net'
import { join } from 'node:path'
import type { Duplex } from 'node:stream'
import { TLSSocket } from 'node:tls'
import { fileURLToPath } from 'node:url'
import { address, config, issue, owned, pem, readRequest, root, type Root } from './ca.ts'

// The ACME responder of a local host: the subset of RFC 8555 that acme-client
// 1.3.7 uses (one account with an RS256 key, one DNS name per order, HTTP-01).
// QEMU's guestfwd runs it for each guest connection, so every request is a new
// process and all state (the account, orders and nonces) lives in the host's
// store. acme-client neither sends SNI nor checks the server's name, so the
// root's scope is what authenticates this responder; it signs only the host's
// own name and names under it, after reading the challenge through the
// forwarded loopback port.

const base = 'https://' + address
/** The ACME directory a local host's user-data names. */
export const directory = base + '/directory'

/** One local host, as its responder serves it. */
export interface Site {
	root: Root
	/** The host's store: `~/.config/ajo/hosts/<host>/acme`. */
	store: string
	/** The host name, ending in `.localhost`: the responder signs it and names under it. */
	host: string
	/** The loopback port forwarded to the guest's port 80, where challenges are read. */
	port: number
}

/** Days a certificate lives. acme-client renews one of 10 days or less once half is left, but always 3 days early, so a shorter life renews on every run. */
const lifetime = 7
const nonceLife = 5 * 60e3
const nonceLimit = 256
const orderLife = 864e5
const idPattern = /^[0-9a-z]{9}[A-Za-z0-9_-]{22}$/
const namePattern = /^(?=.{1,253}$)[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)+$/
const b64 = /^[A-Za-z0-9_-]*$/
const statuses = ['pending', 'ready', 'valid', 'invalid']

interface Jwk { e: string; kty: 'RSA'; n: string }
interface Order { name: string; token: string; status: string; error?: string; certificate?: string }

class Problem extends Error {
	readonly status: number
	readonly type: string
	constructor(status: number, type: string, detail: string) {
		super(detail)
		this.status = status
		this.type = type
	}
}
const malformed = (detail: string) => new Problem(400, 'malformed', detail)

const object = (value: unknown): value is Record<string, unknown> => value !== null && typeof value === 'object' && !Array.isArray(value)
const exactly = (value: unknown, ...keys: string[]): value is Record<string, unknown> =>
	object(value) && Object.keys(value).sort().join() === keys.sort().join()
const encoded = (value: unknown): value is string => typeof value === 'string' && b64.test(value)

const random = (size: number) => randomBytes(size).toString('base64url')
/** A time-ordered identifier: base-36 milliseconds, then 128 random bits. */
const id = () => Date.now().toString(36).padStart(9, '0') + random(16)
const born = (name: string) => parseInt(name.slice(0, 9), 36)
const expires = (name: string) => new Date(born(name) + orderLife).toISOString()

/** Removes entries older than `life` and, oldest first, those beyond `limit`. */
function prune(folder: string, life: number, limit = Infinity) {
	const names = readdirSync(folder).sort()
	names.forEach((name, i) => {
		if (!(Date.now() - born(name) < life) || names.length - i > limit) rmSync(join(folder, name), { force: true })
	})
}

function save(path: string, value: unknown) {
	const temp = path + '.' + random(6)
	writeFileSync(temp, JSON.stringify(value), { mode: 0o600, flag: 'wx' })
	renameSync(temp, path)
}

/** A store record, checked by `valid`; undefined when there is none. */
function load<T>(path: string, valid: (value: unknown) => value is T): T | undefined {
	let text
	try { text = owned(path, false) } catch (error) {
		if ((error as NodeJS.ErrnoException).code === 'ENOENT') return undefined
		throw error
	}
	const value = JSON.parse(text)
	if (!valid(value)) throw new Error(`${path} is not a valid record`)
	return value
}
const isJwk = (value: unknown): value is Jwk => exactly(value, 'e', 'kty', 'n') && value.kty === 'RSA' && encoded(value.e) && encoded(value.n)
const within = (name: unknown, host: string): name is string =>
	typeof name === 'string' && namePattern.test(name) && (name === host || name.endsWith('.' + host))

/** Issues a nonce, accepted once within five minutes. */
function nonce(site: Site) {
	const folder = join(site.store, 'nonces')
	prune(folder, nonceLife, nonceLimit - 1)
	const value = id()
	writeFileSync(join(folder, value), '', { mode: 0o600, flag: 'wx' })
	return value
}
/** Accepts a nonce once: the first request that removes it wins. */
function spend(site: Site, value: unknown) {
	if (typeof value !== 'string' || !idPattern.test(value) || !(Date.now() - born(value) < nonceLife)) return false
	try { unlinkSync(join(site.store, 'nonces', value)); return true } catch (error) {
		if ((error as NodeJS.ErrnoException).code === 'ENOENT') return false
		throw error
	}
}

async function read(request: IncomingMessage) {
	const chunks: Buffer[] = []
	let size = 0
	for await (const chunk of request as AsyncIterable<Buffer>) {
		size += chunk.length
		if (size > 65536) throw new Problem(413, 'malformed', 'The request is larger than 64 KiB')
		chunks.push(chunk)
	}
	return Buffer.concat(chunks).toString('utf8')
}
function json(text: string) {
	try { return JSON.parse(text) as unknown } catch { throw malformed('The request is not JSON') }
}

/** Verifies the flattened JWS of a POST and returns its payload (undefined for POST-as-GET) and key. */
async function signed(site: Site, request: IncomingMessage, account: Jwk | undefined) {
	if (request.headers['content-type'] !== 'application/jose+json') throw new Problem(415, 'malformed', 'The request must be application/jose+json')
	const body = json(await read(request))
	if (!exactly(body, 'protected', 'payload', 'signature') || !encoded(body.protected) || !encoded(body.payload) || !encoded(body.signature)) {
		throw malformed('The request is not a flattened JWS')
	}
	const header = json(Buffer.from(body.protected, 'base64url').toString('utf8'))
	if (!exactly(header, 'alg', 'jwk', 'nonce', 'url') && !exactly(header, 'alg', 'kid', 'nonce', 'url')) throw malformed('The protected header has unexpected fields')
	if (header.alg !== 'RS256') throw new Problem(400, 'badSignatureAlgorithm', 'Only RS256 is accepted')
	if (header.url !== base + request.url) throw new Problem(401, 'unauthorized', 'The signed URL is not this resource')
	if (!spend(site, header.nonce)) throw new Problem(400, 'badNonce', 'The nonce is unknown, expired or used')
	const newAccount = request.url === '/account/new'
	let jwk
	if (newAccount) {
		if (!isJwk(header.jwk)) throw malformed('A new account is signed with its RSA key as jwk')
		jwk = { e: header.jwk.e, kty: 'RSA' as const, n: header.jwk.n }
	} else {
		if (!account || header.kid !== base + '/account') throw new Problem(400, 'accountDoesNotExist', 'Sign with the account as kid')
		jwk = account
	}
	let key
	try { key = createPublicKey({ key: jwk, format: 'jwk' }) } catch { throw new Problem(400, 'badPublicKey', 'The key is not an RSA public key') }
	const bits = key.asymmetricKeyDetails?.modulusLength ?? 0
	if (bits < 2048 || bits > 4096) throw new Problem(400, 'badPublicKey', 'The RSA key must have 2048 to 4096 bits')
	if (!verify('sha256', Buffer.from(body.protected + '.' + body.payload), key, Buffer.from(body.signature, 'base64url'))) {
		throw new Problem(403, 'unauthorized', 'The JWS signature does not verify')
	}
	return { payload: body.payload === '' ? undefined : json(Buffer.from(body.payload, 'base64url').toString('utf8')), jwk }
}

/** RFC 7638 thumbprint of the account key, as a key authorization ends. */
const thumbprint = (jwk: Jwk) => createHash('sha256').update(`{"e":"${jwk.e}","kty":"RSA","n":"${jwk.n}"}`).digest('base64url')

/** Reads the challenge through the forwarded port 80, with the name as Host; undefined when it matches. */
function check(site: Site, order: Order, expected: string) {
	return new Promise<string | undefined>(done => {
		const where = `http://${order.name}/.well-known/acme-challenge/${order.token}`
		const request = get({ host: '127.0.0.1', port: site.port, path: '/.well-known/acme-challenge/' + order.token, headers: { Host: order.name }, agent: false, timeout: 10_000 }, response => {
			let text = ''
			response.setEncoding('latin1')
			response.on('data', (chunk: string) => { text += chunk; if (text.length > 1024) response.destroy() })
			response.on('close', () => {
				if (response.statusCode !== 200) done(`${where} answered HTTP ${response.statusCode}`)
				else done(response.complete && text.replace(/\s+$/, '') === expected ? undefined : `${where} did not answer the key authorization`)
			})
		})
		request.on('timeout', () => request.destroy(new Error('no answer in 10 s')))
		request.on('error', error => done(`${where} could not be read: ${error.message}`))
		request.end()
	})
}

function view(order: Order, name: string) {
	const status = order.status === 'pending' ? 'pending' : order.status === 'invalid' ? 'invalid' : 'valid'
	const challenge = {
		type: 'http-01', url: `${base}/challenge/${name}`, token: order.token, status,
		...(order.error && { error: { type: 'urn:ietf:params:acme:error:incorrectResponse', detail: order.error } }),
	}
	return {
		order: {
			status: order.status, expires: expires(name), identifiers: [{ type: 'dns', value: order.name }],
			authorizations: [`${base}/authz/${name}`], finalize: `${base}/finalize/${name}`,
			...(order.certificate && { certificate: `${base}/certificate/${name}` }),
		},
		authorization: { status, expires: expires(name), identifier: { type: 'dns', value: order.name }, challenges: [challenge] },
		challenge,
	}
}

type Answer = { status: number; body?: unknown; type?: string; location?: string }

async function post(site: Site, request: IncomingMessage): Promise<Answer> {
	const accountPath = join(site.store, 'account.json')
	const account = load(accountPath, isJwk)
	const { payload, jwk } = await signed(site, request, account)
	const [, kind, name = ''] = /^\/([a-z]+)\/([A-Za-z0-9_-]+)$/.exec(request.url!) ?? []
	const location = base + '/account'

	if (kind === 'account' && name === 'new') {
		if (!object(payload)) throw malformed('newAccount takes an object')
		if (account) {
			if (account.n === jwk.n && account.e === jwk.e) return { status: 200, body: { status: 'valid' }, location }
			if (payload.onlyReturnExisting === true) throw new Problem(400, 'accountDoesNotExist', 'No account has this key')
			throw new Problem(403, 'unauthorized', 'This host already has its one account')
		}
		if (payload.onlyReturnExisting === true) throw new Problem(400, 'accountDoesNotExist', 'No account has this key')
		try { writeFileSync(accountPath, JSON.stringify(jwk), { mode: 0o600, flag: 'wx' }) } catch (error) {
			if ((error as NodeJS.ErrnoException).code === 'EEXIST') throw new Problem(403, 'unauthorized', 'This host already has its one account')
			throw error
		}
		return { status: 201, body: { status: 'valid' }, location }
	}

	const orders = join(site.store, 'orders')
	if (kind === 'order' && name === 'new') {
		const identifiers = exactly(payload, 'identifiers') && Array.isArray(payload.identifiers) ? payload.identifiers : undefined
		const [identifier] = identifiers ?? []
		if (!identifiers || identifiers.length !== 1 || !exactly(identifier, 'type', 'value')) throw malformed('An order names exactly one identifier')
		if (identifier.type !== 'dns' || !within(identifier.value, site.host)) {
			throw new Problem(400, 'rejectedIdentifier', `This responder signs only ${site.host} and names under it`)
		}
		prune(orders, orderLife)
		const created = id()
		const order = { name: identifier.value, token: random(32), status: 'pending' }
		save(join(orders, created + '.json'), order)
		return { status: 201, body: view(order, created).order, location: `${base}/order/${created}` }
	}

	const path = join(orders, name + '.json')
	const order = idPattern.test(name) && Date.now() - born(name) < orderLife ? load(path, (value): value is Order =>
		(exactly(value, 'name', 'token', 'status') || exactly(value, 'name', 'token', 'status', 'error') || exactly(value, 'name', 'token', 'status', 'certificate'))
		&& within(value.name, site.host) && typeof value.token === 'string' && /^[A-Za-z0-9_-]{43}$/.test(value.token)
		&& statuses.includes(value.status as string) && (value.status === 'invalid') === ('error' in value) && (value.status === 'valid') === ('certificate' in value)
		&& ['string', 'undefined'].includes(typeof value.error) && ['string', 'undefined'].includes(typeof value.certificate)) : undefined
	if (!order) throw new Problem(404, 'malformed', 'No such resource')

	if (kind === 'challenge' && payload !== undefined) {
		if (!exactly(payload)) throw malformed('A challenge response is {}')
		if (order.status === 'pending') {
			const error = await check(site, order, order.token + '.' + thumbprint(jwk))
			Object.assign(order, error ? { status: 'invalid', error } : { status: 'ready' })
			save(path, order)
		}
	}
	if (kind === 'finalize') {
		if (!exactly(payload, 'csr') || !encoded(payload.csr)) throw malformed('finalize takes { csr }')
		if (order.status !== 'ready') throw new Problem(403, 'orderNotReady', `The order is ${order.status}`)
		let csr
		try { csr = readRequest(Buffer.from(payload.csr, 'base64url')) } catch (error) {
			throw new Problem(400, 'badCSR', 'The CSR is not valid: ' + (error as Error).message)
		}
		if (csr.names.length !== 1 || csr.names[0] !== order.name) throw new Problem(400, 'badCSR', `The CSR must name exactly ${order.name}`)
		Object.assign(order, { status: 'valid', certificate: pem(issue(site.root, csr.spki, [order.name], lifetime)) + site.root.pem })
		save(path, order)
	}
	const views = view(order, name)
	if (kind === 'order' || kind === 'finalize') return { status: 200, body: views.order }
	if (kind === 'authz') return { status: 200, body: views.authorization }
	if (kind === 'challenge') return { status: 200, body: views.challenge }
	if (kind === 'certificate' && order.certificate) return { status: 200, body: order.certificate, type: 'application/pem-certificate-chain' }
	throw new Problem(404, 'malformed', 'No such resource')
}

async function answer(site: Site, request: IncomingMessage): Promise<Answer> {
	if (request.method === 'GET' && request.url === '/directory') {
		return { status: 200, body: { newNonce: base + '/nonce', newAccount: base + '/account/new', newOrder: base + '/order/new', revokeCert: base + '/revoke' } }
	}
	if ((request.method === 'HEAD' || request.method === 'GET') && request.url === '/nonce') return { status: request.method === 'HEAD' ? 200 : 204 }
	if (request.method === 'POST') return post(site, request)
	throw new Problem(405, 'malformed', 'Method not allowed')
}

async function handle(site: Site, request: IncomingMessage, response: ServerResponse) {
	let result: Answer
	try { result = await answer(site, request) } catch (error) {
		result = error instanceof Problem
			? { status: error.status, body: { type: 'urn:ietf:params:acme:error:' + error.type, detail: error.message }, type: 'application/problem+json' }
			: { status: 500, body: { type: 'urn:ietf:params:acme:error:serverInternal', detail: 'The responder failed' }, type: 'application/problem+json' }
	}
	const text = result.body === undefined ? '' : typeof result.body === 'string' ? result.body : JSON.stringify(result.body)
	const headers: Record<string, string | number> = { 'Content-Length': Buffer.byteLength(text), 'Cache-Control': 'no-store' }
	if (text) headers['Content-Type'] = result.type ?? 'application/json'
	if (result.location) headers.Location = result.location
	if (request.method !== 'GET' || request.url === '/nonce') headers['Replay-Nonce'] = nonce(site)
	response.writeHead(result.status, headers)
	// One string write, so the head and body leave in one TLS record: acme-client
	// stops reading a body at its first short read.
	response.end(text)
}

/**
 * Serves one guest connection on `socket` until it closes: TLS with a leaf for
 * the responder's address from the machine's root, then HTTP/1.x.
 */
export function respond(socket: Duplex, site: Site) {
	if (!namePattern.test(site.host) || !site.host.endsWith('.localhost')) throw new Error(`${site.host} is not a local host name`)
	for (const folder of ['nonces', 'orders']) mkdirSync(join(site.store, folder), { recursive: true, mode: 0o700 })
	const { privateKey, publicKey } = generateKeyPairSync('ec', { namedCurve: 'P-256' })
	const cert = pem(issue(site.root, publicKey.export({ type: 'spki', format: 'der' }), [address], 1))
	const secure = new TLSSocket(socket, { isServer: true, key: privateKey.export({ type: 'pkcs8', format: 'pem' }), cert })
	const server = createServer({ maxHeaderSize: 8192 }, (request, response) => {
		handle(site, request, response).catch(() => response.destroy())
	})
	server.emit('connection', secure)
	return new Promise<void>(done => secure.once('close', () => done()))
}

// `node --no-warnings acme.js <host>`: QEMU's guestfwd command, one process per
// connection with the socket on descriptors 0 to 2, so nothing is ever logged.
if (process.argv[1] && realpathSync(process.argv[1]) === fileURLToPath(import.meta.url)) {
	setTimeout(() => process.exit(1), 60_000)
	const home = config()
	const host = process.argv[2] ?? ''
	Promise.resolve()
		.then(() => respond(new Socket({ fd: 0, readable: true, writable: true }), { root: root(join(home, 'ca')), store: join(home, 'hosts', host, 'acme'), host, port: 80 }))
		.then(() => process.exit(0), () => process.exit(1))
}
