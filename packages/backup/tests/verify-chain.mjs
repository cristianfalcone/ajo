// Verify one spool-layout generation directory as a signed chain under the
// restore writer key, then print each unit's name, kind and hashes for the
// harness to decrypt and apply in order.
import { createPublicKey, verify } from 'node:crypto'
import { readdirSync, readFileSync } from 'node:fs'
import { validateChain } from '../runtime/descriptor.js'
import { sequenceName } from '../runtime/logic.js'

const [directory, encodedPublicKey, writerKeyId] = process.argv.slice(2)
if (!directory || !encodedPublicKey || !writerKeyId || process.argv.length !== 5) {
	throw new Error('usage: verify-chain <generation-directory> <writer-public-key-base64> <writer-key-id>')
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

const names = readdirSync(directory).filter(name => name.endsWith('.unit.tsv')).sort()
names.forEach((name, index) => {
	if (name !== `${sequenceName(index)}.unit.tsv`) throw new Error(`descriptor file order breaks at ${name}`)
})
const chain = validateChain(names.map(name => readFileSync(`${directory}/${name}`, 'utf8')),
	(message, signature) => verify(null, message, publicKey, signature))
if (!chain.valid) throw new Error(chain.reason)
if (!chain.records.length) throw new Error('generation has no descriptors')
for (const [index, record] of chain.records.entries()) {
	if (record.writer_key_id !== writerKeyId) throw new Error('descriptor writer key differs from the restore key')
	console.log([sequenceName(index), record.kind, record.ciphertext_sha256, record.plaintext_sha256,
		record.parent_plaintext_sha256, record.result_image_sha256].join('\t'))
}
