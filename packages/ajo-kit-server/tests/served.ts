import { generateKeyPairSync } from 'node:crypto'
import type { RequestListener } from 'node:http'
import { createServer } from 'node:https'
import type { AddressInfo } from 'node:net'
import { issue, pem, type Root } from '../src/host/ca.ts'

/** A real HTTPS server on a loopback port, answered by `handle`, whose certificate for `names` the root `ca` issued. */
export async function served(ca: Root, names: string[], handle: RequestListener) {
	const { privateKey, publicKey } = generateKeyPairSync('ec', { namedCurve: 'P-256' })
	const cert = pem(issue(ca, publicKey.export({ type: 'spki', format: 'der' }), names, 7))
	const server = createServer({ key: privateKey.export({ type: 'pkcs8', format: 'pem' }), cert }, handle)
	await new Promise<void>(done => server.listen(0, '127.0.0.1', done))
	return {
		port: (server.address() as AddressInfo).port,
		close: () => new Promise<void>(done => { server.closeAllConnections(); server.close(() => done()) }),
	}
}
