import app from 'runtime:app'
import {
	applyPages, diffPages, listDirectory, makeDirectory, readBytes, readText,
	removeFile, sha256File, stat, statfs, watchDirectory, writeAtomic, writeBytesCreate
} from 'runtime:fs'
import * as fsModule from 'runtime:fs'
import open from 'runtime:sqlite'
import { ageEncryptFile } from 'runtime:crypto'
import { files } from 'runtime:http'

const [root, outside, oversized, textHash, binaryHash, oversizedHash, byteLimitText] = app.argv
const byteLimit = Number(byteLimitText)
const input = `${root}/input.txt`
const binary = `${root}/binary.dat`
const atomic = `${root}/atomic.txt`
const atomicBinary = `${root}/atomic.bin`
const watched = `${root}/watched.txt`
const listing = `${root}/listing`
const crowded = `${root}/crowded`
const made = `${root}/made`
const removed = `${root}/remove.txt`
const removeDirectory = `${root}/remove-directory`
const removeLink = `${root}/remove-link`
const created = `${root}/created.bin`
const createExisting = `${root}/create-existing.bin`
const createOversized = `${root}/create-oversized.bin`

const rejects = (call, fragment) => {
	try {
		call()
		return false
	} catch (error) {
		return error instanceof Error && error.message.includes(fragment)
	}
}

const rejectsExactly = (call, message) => {
	try {
		call()
		return false
	} catch (error) {
		return error instanceof Error && error.message.length > 0 && message.length > 0 &&
			error.message === message
	}
}

const text = readText(input)
console.log('read', text === 'alpha beta gamma\n', new TextDecoder().decode(readBytes(input, 6, 4)) === 'beta',
	!('readRange' in fsModule) && !('writeBytesAtomic' in fsModule))
const expectedBytes = Uint8Array.fromHex('00fffe80410a')
const binaryBytes = readBytes(binary, 0, expectedBytes.length)
const window = readBytes(binary, 1, 3)
writeAtomic(atomicBinary, binaryBytes)
console.log('bytes',
	binaryBytes.toHex() === expectedBytes.toHex(),
	window.toHex() === 'fffe80',
	readBytes(binary, 4, 8).toHex() === '410a',
	readBytes(atomicBinary, 0, expectedBytes.length).toHex() === expectedBytes.toHex(),
)
console.log('bytes-reject',
	rejects(() => readBytes(binary, 0, byteLimit + 1), 'length'),
	rejects(() => writeAtomic(`${root}/oversized.bin`, new Uint8Array(byteLimit + 1)), byteLimitText),
	rejects(() => readBytes(`${outside}/secret.txt`, 0, 1), 'outside declared roots'),
	rejects(() => writeAtomic(`${outside}/binary.dat`, expectedBytes), 'outside declared roots'),
	rejects(() => writeAtomic(`${root}/wrong-bytes.bin`, [1]), 'string or Uint8Array'),
)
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
console.log('atomic', readText(atomic) === 'complete replacement',
	readBytes(atomicBinary, 0, expectedBytes.length).toHex() === expectedBytes.toHex())

console.log('confine',
	rejects(() => readText(`${outside}/secret.txt`), 'outside declared roots'),
	rejects(() => readText(`${root}/../outside/secret.txt`), 'normalized'),
	rejects(() => readText(`${root}/link/secret.txt`), 'within declared roots'),
	rejects(() => readText(input, { maxBytes: 8 }), 'exceeds maxBytes'),
	rejects(() => readText(oversized), 'exceeds maxBytes'),
	rejects(() => readText(input, { maxBytes: byteLimit + 1 }), 'maxBytes'),
	rejects(() => readText(`${input}\0`), 'contain no NUL'),
	rejects(() => readText(`${root}/${'x'.repeat(4096)}`), '1 to 4096 bytes'),
)

const entries = listDirectory(listing)
const joinedEntries = entries.join(',')
console.log('directory', entries.length === 3,
	joinedEntries.length > 0 && joinedEntries === 'Beta,alpha,zeta')
console.log('directory-reject',
	rejects(() => listDirectory(input), 'must name a directory'),
	rejects(() => listDirectory(`${root}/missing-directory`), 'cannot resolve filesystem path'),
	rejects(() => listDirectory(outside), 'outside declared roots'),
	rejects(() => listDirectory(crowded), 'more than 4096 entries'),
)

makeDirectory(made)
const madeType = stat(made).type
console.log('mkdir', madeType.length > 0 && madeType === 'directory', listDirectory(root).includes('made'))
console.log('mkdir-reject',
	rejects(() => makeDirectory(made), 'destination already exists'),
	rejects(() => makeDirectory(`${root}/missing-parent/child`), 'parent directory'),
	rejects(() => makeDirectory(`${outside}/made`), 'outside declared roots'),
)

removeFile(removed)
console.log('remove',
	rejects(() => stat(removed), 'cannot resolve filesystem path'),
	!listDirectory(root).includes('remove.txt'))
console.log('remove-reject',
	rejects(() => removeFile(removed), 'cannot inspect removeFile path'),
	rejects(() => removeFile(removeDirectory), 'must name a regular file'),
	rejects(() => removeFile(removeLink), 'must name a regular file'),
	rejects(() => removeFile(`${outside}/secret.txt`), 'outside declared roots'),
)

const createBytes = Uint8Array.fromHex('0001feff')
writeBytesCreate(created, createBytes)
const createdHex = readBytes(created, 0, createBytes.length).toHex()
const expectedCreatedHex = createBytes.toHex()
const existingRejected = rejects(() => writeBytesCreate(createExisting, createBytes),
	'destination already exists')
const existingHex = readBytes(createExisting, 0, 4).toHex()
console.log('create', createdHex.length > 0 && expectedCreatedHex.length > 0 &&
	createdHex === expectedCreatedHex)
console.log('create-reject',
	existingRejected,
	existingHex.length > 0 && existingHex === '6b656570',
	rejects(() => writeBytesCreate(createOversized, new Uint8Array(byteLimit + 1)), byteLimitText),
	rejects(() => stat(createOversized), 'cannot resolve filesystem path'),
	rejects(() => writeBytesCreate(`${root}/missing-parent/file`, createBytes), 'parent directory'),
	rejects(() => writeBytesCreate(`${outside}/created.bin`, createBytes), 'outside declared roots'),
	rejects(() => writeBytesCreate(`${root}/wrong-bytes.bin`, 'bytes'), 'Uint8Array'),
)

const pageBase = `${root}/page-base.db`
const database = open(pageBase)
database.exec('PRAGMA journal_mode=DELETE; CREATE TABLE payload(value BLOB NOT NULL)')
database.prepare('INSERT INTO payload VALUES(?1)').run([new Uint8Array(12000)])
database.close()
const pageBytes = readBytes(pageBase, 0, stat(pageBase).size)
const headerBytes = readBytes(pageBase, 16, 2)
const encodedPageSize = headerBytes[0] * 256 + headerBytes[1]
const pageSize = encodedPageSize === 1 ? 65536 : encodedPageSize
const pageCount = pageBytes.length / pageSize

const pageSame = `${root}/page-same.db`
const sameDelta = `${root}/page-same.delta`
const sameApplied = `${root}/page-same-applied.db`
writeAtomic(pageSame, pageBytes)
const same = diffPages(pageBase, pageSame, sameDelta)
applyPages(pageBase, sameDelta, sameApplied)
const sameAppliedHash = sha256File(sameApplied)
const sameHash = sha256File(pageSame)
const deltaMagic = readBytes(sameDelta, 0, 8).toHex()
const expectedDeltaMagic = '414a4f444c543300'
console.log('pages-identical', pageSize >= 512 && pageSize <= 65536 &&
	(pageSize & (pageSize - 1)) === 0 && same.pageSize === pageSize,
	deltaMagic.length > 0 && expectedDeltaMagic.length > 0 && deltaMagic === expectedDeltaMagic,
	same.changedPages === 0 && same.deltaBytes === 68 && stat(sameDelta).size === 68,
	sameAppliedHash.length > 0 && sameHash.length > 0 && sameAppliedHash === sameHash)

const pageSingle = `${root}/page-single.db`
const singleDelta = `${root}/page-single.delta`
const singleApplied = `${root}/page-single-applied.db`
const singleBytes = pageBytes.slice()
singleBytes[pageSize + 10] ^= 1
writeAtomic(pageSingle, singleBytes)
const single = diffPages(pageBase, pageSingle, singleDelta)
applyPages(pageBase, singleDelta, singleApplied)
const singleAppliedHash = sha256File(singleApplied)
const singleHash = sha256File(pageSingle)
console.log('pages-single', single.changedPages === 1,
	single.deltaBytes === 68 + 8 + pageSize,
	singleAppliedHash.length > 0 && singleHash.length > 0 && singleAppliedHash === singleHash)

const pageGrowth = `${root}/page-growth.db`
const growthDelta = `${root}/page-growth.delta`
const growthApplied = `${root}/page-growth-applied.db`
const growthBytes = new Uint8Array(pageBytes.length + pageSize)
growthBytes.set(pageBytes)
growthBytes[pageBytes.length] = 0x7a
writeAtomic(pageGrowth, growthBytes)
const growth = diffPages(pageBase, pageGrowth, growthDelta)
applyPages(pageBase, growthDelta, growthApplied)
const growthAppliedHash = sha256File(growthApplied)
const growthHash = sha256File(pageGrowth)

const pageShrink = `${root}/page-shrink.db`
const shrinkDelta = `${root}/page-shrink.delta`
const shrinkApplied = `${root}/page-shrink-applied.db`
const shrinkBytes = pageBytes.slice(0, pageBytes.length - pageSize)
writeAtomic(pageShrink, shrinkBytes)
const shrink = diffPages(pageBase, pageShrink, shrinkDelta)
applyPages(pageBase, shrinkDelta, shrinkApplied)
const shrinkAppliedHash = sha256File(shrinkApplied)
const shrinkHash = sha256File(pageShrink)
console.log('pages-size',
	pageCount >= 3 && growth.newPages === pageCount + 1 && growth.changedPages === 1,
	growthAppliedHash.length > 0 && growthHash.length > 0 && growthAppliedHash === growthHash,
	shrink.newPages === pageCount - 1 && shrink.changedPages === 0,
	shrinkAppliedHash.length > 0 && shrinkHash.length > 0 && shrinkAppliedHash === shrinkHash,
)

// A WAL-mode image is refused: its main file may not hold the latest pages.
const walBase = `${root}/page-wal.db`
const walDatabase = open(walBase)
walDatabase.exec('CREATE TABLE t(v INTEGER); INSERT INTO t VALUES(1)')
walDatabase.close()
// Independently created databases with identical DDL and transaction shape
// can share the first 100 bytes while their later pages differ. The complete
// parent hash must keep a delta from crossing that collision.
const otherBase = `${root}/page-other.db`
const otherDatabase = open(otherBase)
otherDatabase.exec('PRAGMA journal_mode=DELETE; CREATE TABLE payload(value BLOB NOT NULL)')
otherDatabase.prepare('INSERT INTO payload VALUES(?1)').run([new Uint8Array(12000).fill(1)])
otherDatabase.close()
const baseHeader = readBytes(pageBase, 0, 100).toHex()
const otherHeader = readBytes(otherBase, 0, 100).toHex()
const baseHash = sha256File(pageBase)
const otherHash = sha256File(otherBase)
const mismatch = `${root}/mismatch.db`
console.log('pages-integrity',
	rejects(() => diffPages(walBase, pageSame, `${root}/wal.delta`), 'not WAL'),
	baseHeader.length > 0 && otherHeader.length > 0 && baseHeader === otherHeader &&
		stat(pageBase).size === stat(otherBase).size,
	baseHash.length > 0 && otherHash.length > 0 && baseHash !== otherHash,
	rejectsExactly(() => applyPages(otherBase, singleDelta, mismatch),
		'page delta parent hash mismatch'),
	rejects(() => stat(mismatch), 'cannot resolve filesystem path'),
)

// Opening a FIFO without O_NONBLOCK would block the whole loop until a writer
// appears; every input open instead reaches its regular-file check.
const fifo = `${root}/fifo`
const recipient = 'age1zvkyg2lqzraa2lnjvqej32nkuu0ues2s82hzrye869xeexvn73equnujwj'
console.log('fifo',
	files(root)({ method: 'GET', path: '/fifo', headers: {} }) === null,
	rejectsExactly(() => diffPages(fifo, pageSame, `${root}/fifo.delta`),
		'old database must be a regular SQLite database'),
	rejectsExactly(() => diffPages(pageBase, fifo, `${root}/fifo.delta`),
		'new database must be a regular SQLite database'),
	rejectsExactly(() => applyPages(fifo, sameDelta, `${root}/fifo-applied.db`),
		'old database must be a regular SQLite database'),
	rejectsExactly(() => applyPages(pageBase, fifo, `${root}/fifo-applied.db`),
		'page delta must be a regular file with a complete header'),
	rejectsExactly(() => ageEncryptFile(recipient, fifo, `${root}/fifo.age`),
		'age input path must name a regular file'),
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
