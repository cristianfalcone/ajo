import { createPublicKey, verify } from 'node:crypto'
import { readFileSync } from 'node:fs'
import { verifyDescriptor } from '../runtime/descriptor.js'

const [descriptorPath, encodedPublicKey] = process.argv.slice(2)
if (!descriptorPath || !encodedPublicKey || process.argv.length !== 4) {
	throw new Error('usage: verify-descriptor <descriptor> <writer-public-key-base64>')
}

const raw = Buffer.from(encodedPublicKey, 'base64')
if (raw.length !== 32 || raw.toString('base64').replace(/=+$/, '') !== encodedPublicKey) {
	throw new Error('writer public key encoding is invalid')
}
const prefix = Buffer.from('302a300506032b6570032100', 'hex')
const publicKey = createPublicKey({
	key: Buffer.concat([prefix, raw]),
	format: 'der',
	type: 'spki',
})
verifyDescriptor(readFileSync(descriptorPath, 'utf8'),
	(message, signature) => verify(null, message, publicKey, signature))
