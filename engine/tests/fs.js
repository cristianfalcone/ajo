import app from 'runtime:app'
import { readRange, readText, sha256File, stat, statfs, watchDirectory, writeAtomic } from 'runtime:fs'

const [root, outside, oversized, textHash, binaryHash, oversizedHash] = app.argv
const input = `${root}/input.txt`
const binary = `${root}/binary.dat`
const atomic = `${root}/atomic.txt`
const watched = `${root}/watched.txt`

const rejects = (call, fragment) => {
	try {
		call()
		return false
	} catch (error) {
		return error instanceof Error && error.message.includes(fragment)
	}
}

const text = readText(input)
console.log('read', text === 'alpha beta gamma\n', readRange(input, 6, 4) === 'beta')
const textReceipt = sha256File(input)
const binaryReceipt = sha256File(binary)
const oversizedReceipt = sha256File(oversized)
console.log('sha256',
	textReceipt.length > 0 && textHash.length > 0 && textReceipt === textHash,
	binaryReceipt.length > 0 && binaryHash.length > 0 && binaryReceipt === binaryHash,
	oversizedReceipt.length > 0 && oversizedHash.length > 0 && oversizedReceipt === oversizedHash,
)
console.log('hash-confine',
	rejects(() => sha256File(`${outside}/secret.txt`), 'outside declared roots'),
	rejects(() => sha256File(root), 'must name a file'),
	rejects(() => sha256File(`${root}/missing`), 'cannot resolve filesystem path'),
)

const file = stat(input)
const directory = stat(root)
console.log('stat', file.size === 17, file.mtime > 0, file.type === 'file' && directory.type === 'directory')

const disk = statfs(root)
console.log('statfs', disk.totalBytes > 0 && disk.freeBytes >= 0 && disk.freeBytes <= disk.totalBytes)

writeAtomic(atomic, 'complete replacement')
console.log('atomic', readText(atomic) === 'complete replacement')

console.log('confine',
	rejects(() => readText(`${outside}/secret.txt`), 'outside declared roots'),
	rejects(() => readText(`${root}/../outside/secret.txt`), 'normalized'),
	rejects(() => readText(`${root}/link/secret.txt`), 'within declared roots'),
	rejects(() => readText(input, { maxBytes: 8 }), 'exceeds maxBytes'),
	rejects(() => readText(oversized), 'exceeds maxBytes'),
	rejects(() => readText(input, { maxBytes: 8388609 }), 'maxBytes'),
)

await new Promise((resolve, reject) => {
	let created = false
	let modified = false
	let dispose
	const deadline = setTimeout(() => {
		if (dispose) dispose()
		reject(new Error('directory watch timed out'))
	}, 2000)
	dispose = watchDirectory(root, () => {
		let value
		try { value = readText(watched) } catch { return }
		if (value === 'one' && !created) {
			created = true
			setTimeout(() => writeAtomic(watched, 'two'), 10)
		} else if (value === 'two') {
			modified = true
			dispose()
			clearTimeout(deadline)
			console.log('watch', created, modified)
			resolve()
		}
	})
	setTimeout(() => writeAtomic(watched, 'one'), 10)
})
