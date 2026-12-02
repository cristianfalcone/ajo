// Materialize one source generation entirely from the remote catalog:
// walk the paginated listing (protocol D), select objects by app
// properties, download every payload and descriptor by ID, and name them
// with the spool layout so the restore proof can run unchanged. Every
// deviation exits nonzero naming itself; a dropped page or an incomplete
// search is failure, never a shorter catalog.
import { mkdir, writeFile } from 'node:fs/promises'
import { join } from 'node:path'

const [origin, rootId, sourceId, generation, output, access] = process.argv.slice(2)
if (!origin || !rootId || !sourceId || !generation || !output || !access) {
	console.error('usage: restore-remote.mjs ORIGIN ROOT_ID SOURCE GENERATION OUTPUT_DIR ACCESS_TOKEN')
	process.exit(2)
}

const fail = reason => {
	console.error(`[ajo] [error] restore-remote: ${reason}`)
	process.exit(1)
}

const get = async (path, accept) => {
	const response = await fetch(`${origin}${path}`, {
		headers: { authorization: `Bearer ${access}` },
	})
	if (response.status !== 200) fail(`${path} answered status ${response.status}`)
	return accept === 'bytes'
		? new Uint8Array(await response.arrayBuffer())
		: response.json()
}

const catalog = []
let pageToken
for (let page = 0; page < 1000; page++) {
	const query = new URLSearchParams({ q: `'${rootId}' in parents and trashed = false` })
	if (pageToken !== undefined) query.set('pageToken', pageToken)
	const listing = await get(`/drive/v3/files?${query}`)
	if (listing.incompleteSearch !== false) fail('the listing reported an incomplete search')
	if (!Array.isArray(listing.files)) fail('the listing carries no file array')
	catalog.push(...listing.files)
	pageToken = listing.nextPageToken
	if (pageToken === undefined) break
	if (pageToken === '') fail('the listing returned an empty page token')
}

const selected = new Map()
for (const file of catalog) {
	const properties = file.appProperties ?? {}
	if (properties.ajo_source !== sourceId || properties.ajo_generation !== generation) continue
	if (file.isAppAuthorized !== true || file.trashed !== false) {
		fail(`catalog object ${file.id} is not an authorized live object`)
	}
	const sequence = Number(properties.ajo_sequence)
	const kind = properties.ajo_kind
	if (!Number.isSafeInteger(sequence) || sequence < 0 ||
		(kind !== 'payload' && kind !== 'descriptor')) {
		fail(`catalog object ${file.id} carries invalid routing properties`)
	}
	const key = `${sequence}:${kind}`
	if (selected.has(key)) fail(`catalog holds duplicate objects for unit ${key}`)
	selected.set(key, file)
}
if (!selected.size) fail('the catalog holds no objects for the requested generation')

const sequences = [...new Set([...selected.keys()].map(key => Number(key.split(':')[0])))]
	.sort((left, right) => left - right)
if (sequences[0] !== 0 || sequences.some((value, index) => value !== index)) {
	fail('the remote generation is not a contiguous sequence from zero')
}

await mkdir(output, { recursive: true })
for (const sequence of sequences) {
	const descriptorFile = selected.get(`${sequence}:descriptor`)
	const payloadFile = selected.get(`${sequence}:payload`)
	if (!descriptorFile || !payloadFile) fail(`unit ${sequence} is missing half of its object pair`)
	const name = String(sequence).padStart(20, '0')
	const descriptor = await get(`/drive/v3/files/${descriptorFile.id}?alt=media`, 'bytes')
	const text = new TextDecoder().decode(descriptor)
	const kind = /^kind\t(base|delta)$/m.exec(text)?.[1]
	if (!kind) fail(`downloaded descriptor for unit ${sequence} names no kind`)
	await writeFile(join(output, `${name}.unit.tsv`), descriptor)
	const payload = await get(`/drive/v3/files/${payloadFile.id}?alt=media`, 'bytes')
	if (String(payload.length) !== payloadFile.size) {
		fail(`downloaded payload for unit ${sequence} is ${payload.length} bytes, the catalog says ${payloadFile.size}`)
	}
	await writeFile(join(output, `${name}.${kind}.age`), payload)
}
console.log(`restored_units\t${sequences.length}`)
