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
// A PHC whose inflated m would let one verify allocate gigabytes is refused
// before the worker ever runs; only the engine's own parameters are accepted.
const inflated = '$argon2id$v=19$m=4194304,t=2,p=1$' + hashes[0].slice(prefix.length)
let refused = false
try { await argon2Verify(inflated, 'correct horse') } catch (error) {
	refused = error instanceof Error && error.message.includes('unexpected parameters')
}
console.log('4', refused)
const surrogate = await argon2Hash('p\uD800w')
console.log('5', await argon2Verify(surrogate, 'p\uFFFDw'))
let nul = false
try { await argon2Verify(`${hashes[0]}\0`, 'correct horse') } catch (error) {
	nul = error instanceof TypeError && error.message.includes('contain no NUL')
}
console.log('6', nul)
