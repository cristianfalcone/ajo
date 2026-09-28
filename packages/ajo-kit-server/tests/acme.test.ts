import { createHash, createPublicKey, generateKeyPairSync, sign, X509Certificate, type KeyObject } from 'node:crypto'
import { mkdtempSync, readdirSync, readFileSync, rmSync, statSync } from 'node:fs'
import { createServer as createHttp, type Server } from 'node:http'
import { request as send, type RequestOptions } from 'node:https'
import { createServer, type AddressInfo, type Server as Listener } from 'node:net'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { PassThrough } from 'node:stream'
import { checkServerIdentity } from 'node:tls'
import { afterEach, beforeEach, describe, expect, it } from 'vitest'
import { directory, respond, type Site } from '../src/host/acme.ts'
import { address, root } from '../src/host/ca.ts'
import { request } from './request.ts'

const base = 'https://' + address
const host = 'notes.localhost'

let dir: string
let site: Site
let responder: Listener
let challenges: Server
/** What the guest's nginx answers for a challenge token, by Host. */
let answer: (host: string, token: string) => string | undefined

beforeEach(async () => {
	dir = mkdtempSync(join(tmpdir(), 'ajo-acme-'))
	challenges = createHttp((request, response) => {
		const [, asked] = /^\/\.well-known\/acme-challenge\/([A-Za-z0-9_-]+)$/.exec(request.url!) ?? []
		const body = asked && answer(request.headers.host!, asked)
		response.writeHead(body ? 200 : 404).end(body || '')
	})
	await new Promise<void>(done => challenges.listen(0, '127.0.0.1', done))
	site = { root: root(join(dir, 'ca')), store: join(dir, 'hosts', host, 'acme'), host, port: (challenges.address() as AddressInfo).port }
	// One process per connection in the product; here one respond per connection.
	responder = createServer(socket => { respond(socket, site) })
	await new Promise<void>(done => responder.listen(0, '127.0.0.1', done))
})
afterEach(() => {
	responder.close()
	challenges.close()
	rmSync(dir, { recursive: true, force: true })
})

interface Reply { status: number; headers: Record<string, string | string[] | undefined>; text: string; json: any }

/** One HTTPS request to the responder, trusting only the root and checking its name. */
function talk(method: string, path: string, body?: string, headers: RequestOptions['headers'] = {}) {
	return new Promise<Reply>((done, fail) => {
		const request = send({
			host: '127.0.0.1', port: (responder.address() as AddressInfo).port, method, path, headers, agent: false, ca: site.root.pem,
			checkServerIdentity: (_, cert) => checkServerIdentity(address, cert),
		}, response => {
			let text = ''
			response.setEncoding('utf8').on('data', chunk => { text += chunk }).on('end', () => {
				let json
				try { json = JSON.parse(text) } catch {}
				done({ status: response.statusCode!, headers: response.headers, text, json })
			})
		})
		request.on('error', fail)
		request.end(body)
	})
}

const account = generateKeyPairSync('rsa', { modulusLength: 2048 })
const b64 = (value: unknown) => Buffer.from(typeof value === 'string' ? value : JSON.stringify(value)).toString('base64url')

/** A flattened JWS as acme-client writes it: RS256, jwk for a new account, else kid. */
function jws(url: string, payload: unknown, nonce: string, key: { privateKey: KeyObject; publicKey: KeyObject } = account, kid: string | null = null) {
	const { e, kty, n } = key.publicKey.export({ format: 'jwk' })
	const head = b64({ alg: 'RS256', ...(kid ? { kid } : { jwk: { e, kty, n } }), nonce, url })
	const body = payload === '' ? '' : b64(payload)
	return JSON.stringify({ protected: head, payload: body, signature: sign('sha256', Buffer.from(head + '.' + body), key.privateKey).toString('base64url') })
}
async function nonce() {
	const reply = await talk('HEAD', '/nonce')
	expect(reply.status).toBe(200)
	return reply.headers['replay-nonce'] as string
}
const jose = { 'Content-Type': 'application/jose+json' }
async function post(path: string, payload: unknown, key = account, kid: string | null = base + '/account') {
	return talk('POST', path, jws(base + path, payload, await nonce(), key, kid), jose)
}
const at = (url: string) => url.slice(base.length)
async function register(key = account) {
	return post('/account/new', { termsOfServiceAgreed: true }, key, null)
}
const thumbprint = (key = account) => {
	const { e, n } = key.publicKey.export({ format: 'jwk' })
	return createHash('sha256').update(`{"e":"${e}","kty":"RSA","n":"${n}"}`).digest('base64url')
}

describe('respond', () => {
	it('issues a week-long certificate to acme-client\'s sequence of requests', async () => {
		const index = await talk('GET', '/directory')
		expect(directory).toBe(base + '/directory')
		expect(index.json).toEqual({ newNonce: base + '/nonce', newAccount: base + '/account/new', newOrder: base + '/order/new', revokeCert: base + '/revoke' })

		const unknown = await post('/account/new', { termsOfServiceAgreed: true, onlyReturnExisting: true }, account, null)
		expect([unknown.status, unknown.json.type]).toEqual([400, 'urn:ietf:params:acme:error:accountDoesNotExist'])
		const created = await register()
		expect([created.status, created.headers.location]).toEqual([201, base + '/account'])
		expect(statSync(join(site.store, 'account.json')).mode & 0o777).toBe(0o600)
		const existing = await post('/account/new', { termsOfServiceAgreed: true, onlyReturnExisting: true }, account, null)
		expect([existing.status, existing.headers.location]).toEqual([200, base + '/account'])

		const name = 'app.notes.localhost'
		const order = await post('/order/new', { identifiers: [{ type: 'dns', value: name }] })
		expect(order.status).toBe(201)
		expect(order.json).toMatchObject({ status: 'pending', identifiers: [{ type: 'dns', value: name }] })
		const authorization = await post(at(order.json.authorizations[0]), '')
		const [challenge] = authorization.json.challenges
		expect(challenge).toMatchObject({ type: 'http-01', status: 'pending' })
		answer = (from, token) => from === name && token === challenge.token ? `${token}.${thumbprint()}\n` : undefined

		const validated = await post(at(challenge.url), {})
		expect([validated.status, validated.json.status]).toEqual([200, 'valid'])
		const location = at(order.headers.location as string)
		expect((await post(location, '')).json.status).toBe('ready')

		const csr = request(dir, 'DNS:' + name)
		const final = await post(at(order.json.finalize), { csr: csr.toString('base64url') })
		expect([final.status, final.json.status]).toEqual([200, 'valid'])
		const chain = await post(at((await post(location, '')).json.certificate), '')
		expect([chain.status, chain.headers['content-type']]).toEqual([200, 'application/pem-certificate-chain'])

		const [leaf, issuer] = chain.text.split(/(?<=-----END CERTIFICATE-----\n)/).map(text => new X509Certificate(text))
		expect(issuer.raw.equals(new X509Certificate(site.root.pem).raw)).toBe(true)
		expect(leaf.verify(issuer.publicKey)).toBe(true)
		expect(leaf.subjectAltName).toBe('DNS:' + name)
		const key = createPublicKey(readFileSync(join(dir, 'request.key')))
		expect(leaf.publicKey.export({ type: 'spki', format: 'der' }).equals(key.export({ type: 'spki', format: 'der' }))).toBe(true)
		expect(Math.round((Date.parse(leaf.validTo) - Date.now()) / 864e5)).toBe(7)
	})

	it('accepts each nonce once', async () => {
		const value = await nonce()
		const body = jws(base + '/account/new', { termsOfServiceAgreed: true }, value, account)
		expect((await talk('POST', '/account/new', body, jose)).status).toBe(201)
		const replay = await talk('POST', '/account/new', body, jose)
		expect([replay.status, replay.json.type]).toEqual([400, 'urn:ietf:params:acme:error:badNonce'])
		expect(replay.headers['replay-nonce']).toMatch(/^[0-9a-z]{9}[A-Za-z0-9_-]{22}$/)
		expect(readdirSync(join(site.store, 'nonces'))).not.toContain(value)
		const invented = jws(base + '/account/new', { termsOfServiceAgreed: true }, '000000000' + 'A'.repeat(22), account)
		expect((await talk('POST', '/account/new', invented, jose)).json.type).toBe('urn:ietf:params:acme:error:badNonce')
	})

	it('orders only the host\'s own name and names under it', async () => {
		await register()
		expect((await post('/order/new', { identifiers: [{ type: 'dns', value: host }] })).status).toBe(201)
		for (const value of ['example.com', 'othernotes.localhost', 'a.other.localhost', 'notes.localhost.example.com', '*.notes.localhost', 'A.notes.localhost', address]) {
			const reply = await post('/order/new', { identifiers: [{ type: 'dns', value }] })
			expect([reply.status, reply.json.type], value).toEqual([400, 'urn:ietf:params:acme:error:rejectedIdentifier'])
		}
		const two = await post('/order/new', { identifiers: [{ type: 'dns', value: host }, { type: 'dns', value: 'a.' + host }] })
		expect(two.json.type).toBe('urn:ietf:params:acme:error:malformed')
		const ip = await post('/order/new', { identifiers: [{ type: 'ip', value: address }] })
		expect(ip.json.type).toBe('urn:ietf:params:acme:error:rejectedIdentifier')
	})

	it('signs nothing when the challenge does not answer the key authorization', async () => {
		await register()
		const order = await post('/order/new', { identifiers: [{ type: 'dns', value: host }] })
		const [challenge] = (await post(at(order.json.authorizations[0]), '')).json.challenges
		answer = (_, token) => token + '.wrong'
		const refused = await post(at(challenge.url), {})
		expect(refused.json).toMatchObject({ status: 'invalid', error: { type: 'urn:ietf:params:acme:error:incorrectResponse' } })
		expect((await post(at(order.headers.location as string), '')).json.status).toBe('invalid')
		answer = (_, token) => `${token}.${thumbprint()}`
		expect((await post(at(challenge.url), {})).json.status).toBe('invalid')
		const final = await post(at(order.json.finalize), { csr: request(dir, 'DNS:' + host).toString('base64url') })
		expect([final.status, final.json.type]).toEqual([403, 'urn:ietf:params:acme:error:orderNotReady'])
	})

	it('reads the challenge from the host\'s port 80 with the name as Host', async () => {
		await register()
		const name = 'b.notes.localhost'
		const order = await post('/order/new', { identifiers: [{ type: 'dns', value: name }] })
		const [challenge] = (await post(at(order.json.authorizations[0]), '')).json.challenges
		answer = (from, token) => from === 'other.notes.localhost' ? `${token}.${thumbprint()}` : undefined
		const refused = await post(at(challenge.url), {})
		expect(refused.json.error.detail).toBe(`http://${name}/.well-known/acme-challenge/${challenge.token} answered HTTP 404`)
	})

	it('refuses a CSR for other names than the order', async () => {
		await register()
		const order = await post('/order/new', { identifiers: [{ type: 'dns', value: host }] })
		const [challenge] = (await post(at(order.json.authorizations[0]), '')).json.challenges
		answer = (_, token) => `${token}.${thumbprint()}`
		await post(at(challenge.url), {})
		for (const san of ['DNS:a.notes.localhost', `DNS:${host},DNS:a.${host}`]) {
			const final = await post(at(order.json.finalize), { csr: request(dir, san).toString('base64url') })
			expect([final.status, final.json.type], san).toEqual([400, 'urn:ietf:params:acme:error:badCSR'])
		}
		const good = await post(at(order.json.finalize), { csr: request(dir, 'DNS:' + host).toString('base64url') })
		expect(good.json.status).toBe('valid')
	})

	it('serves one account and checks every signature and URL', async () => {
		await register()
		const other = generateKeyPairSync('rsa', { modulusLength: 2048 })
		const second = await register(other)
		expect([second.status, second.json.type]).toEqual([403, 'urn:ietf:params:acme:error:unauthorized'])
		const forged = await post('/order/new', { identifiers: [{ type: 'dns', value: host }] }, other)
		expect([forged.status, forged.json.type]).toEqual([403, 'urn:ietf:params:acme:error:unauthorized'])
		const elsewhere = jws(base + '/order/other', { identifiers: [{ type: 'dns', value: host }] }, await nonce(), account, base + '/account')
		expect((await talk('POST', '/order/new', elsewhere, jose)).json.type).toBe('urn:ietf:params:acme:error:unauthorized')
		const plain = await talk('POST', '/order/new', jws(base + '/order/new', {}, await nonce(), account, base + '/account'))
		expect(plain.status).toBe(415)
		const weak = generateKeyPairSync('rsa', { modulusLength: 1024 })
		expect((await register(weak)).json.type).toBe('urn:ietf:params:acme:error:badPublicKey')
		expect(readdirSync(join(site.store, 'orders'))).toEqual([])
	})

	it('serves only a local host name', () => {
		expect(() => respond(new PassThrough(), { ...site, host: 'apps.example.com' })).toThrow('apps.example.com is not a local host name')
	})
})
