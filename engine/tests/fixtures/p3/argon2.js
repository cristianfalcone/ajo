import { argon2Hash, argon2Verify } from 'runtime:crypto'

let hashesDone = false
let timerBeforeHashes = false
const timer = new Promise(resolve => setTimeout(() => {
	timerBeforeHashes = !hashesDone
	resolve()
}, 10))
const hashes = await Promise.all([
	argon2Hash('correct horse'),
	argon2Hash('parallel password')
])
hashesDone = true
await timer
const prefix = '$argon2id$v=19$m=19456,t=2,p=1$'
console.log('1', timerBeforeHashes, hashes.length === 2, hashes.every(hash => hash.startsWith(prefix)))
console.log('2', await argon2Verify(hashes[0], 'correct horse'), (await argon2Verify(hashes[0], 'wrong')) === false)
const bytes = new Uint8Array([0, 1, 2, 255])
const encoded = await argon2Hash(bytes)
console.log('3', encoded.startsWith(prefix), await argon2Verify(encoded, bytes))
