import { createHash } from 'node:crypto'
import { readFileSync, readdirSync } from 'node:fs'
import { join } from 'node:path'
import { rootCertificates } from 'node:tls'

// The App image is always FROM scratch with one layer, so it is written here
// rather than built: the same input gives the same bytes. The host's import
// re-checks platform, user and size; this writer is not a boundary.

interface Entry {
	mode: number
	owner: number
	/** Absent for a directory. */
	data?: Buffer
}

const user = 1000
const media = {
	index: 'application/vnd.oci.image.index.v1+json',
	manifest: 'application/vnd.oci.image.manifest.v1+json',
	config: 'application/vnd.oci.image.config.v1+json',
	layer: 'application/vnd.oci.image.layer.v1.tar',
}

const digest = (data: Buffer) => 'sha256:' + createHash('sha256').update(data).digest('hex')
const blob = (mediaType: string, data: Buffer) => ({ mediaType, digest: digest(data), size: data.length })
const json = (value: unknown) => Buffer.from(JSON.stringify(value))

/** A ustar header; a path over 100 bytes is split at a slash into prefix and name. */
function header(path: string, entry: Entry): Buffer {
	const block = Buffer.alloc(512)
	const name = Buffer.from(path)
	let split = -1
	if (name.length > 100) {
		split = name.lastIndexOf('/', 155)
		if (split < 1 || name.length - split - 1 > 100) throw new Error('Path is too long for the image: ' + path)
		name.copy(block, 345, 0, split)
	}
	name.copy(block, 0, split + 1)
	const octal = (offset: number, width: number, value: number) => block.write(value.toString(8).padStart(width - 1, '0'), offset, 'ascii')
	octal(100, 8, entry.mode)
	octal(108, 8, entry.owner)
	octal(116, 8, entry.owner)
	octal(124, 12, entry.data?.length ?? 0)
	octal(136, 12, 0)
	block.write(entry.data ? '0' : '5', 156, 'ascii')
	block.write('ustar\x0000', 257, 'ascii')
	block.fill(' ', 148, 156)
	let sum = 0
	for (const byte of block) sum += byte
	block.write(sum.toString(8).padStart(6, '0') + '\0', 148, 'ascii')
	return block
}

/** A tar of the tree in path order, so parents precede children and the bytes never depend on the filesystem. */
function tar(tree: Map<string, Entry>): Buffer {
	const parts: Buffer[] = []
	for (const path of [...tree.keys()].sort()) {
		const entry = tree.get(path)!
		parts.push(header(path, entry))
		if (entry.data) parts.push(entry.data, Buffer.alloc(-entry.data.length & 511))
	}
	parts.push(Buffer.alloc(1024))
	return Buffer.concat(parts)
}

/** Adds an entry and its missing parents; a path claimed by a file cannot be claimed again. */
function add(tree: Map<string, Entry>, path: string, entry: Entry) {
	const parts = path.split('/')
	for (let index = 1; index <= parts.length; index++) {
		const prefix = parts.slice(0, index).join('/')
		const last = index === parts.length
		const existing = tree.get(prefix)
		if (parts[index - 1].startsWith('.wh.')) throw new Error('An image path cannot start with .wh.: /' + path)
		if (existing?.data || (existing && last && entry.data)) throw new Error('Two image entries claim /' + prefix)
		if (!existing) tree.set(prefix, last ? entry : { mode: 0o755, owner: 0 })
	}
}

/** Copies a directory of regular files and directories, read-only for the App. */
function copy(tree: Map<string, Entry>, from: string, to: string) {
	for (const item of readdirSync(from, { withFileTypes: true })) {
		const source = join(from, item.name)
		const target = to + '/' + item.name
		if (item.isDirectory()) {
			add(tree, target, { mode: 0o755, owner: 0 })
			copy(tree, source, target)
		} else if (item.isFile()) add(tree, target, { mode: 0o644, owner: 0, data: readFileSync(source) })
		else throw new Error(source + ' is not a regular file or directory')
	}
}

const strings = (value: unknown): value is string[] => Array.isArray(value) && value.every(item => typeof item === 'string')

/**
 * The OCI archive of the sealed App in `dir`: `dist/ajo` at /app, the installed
 * ajo-engine and its notices, a directory owned by the App user for every
 * declared filesystem root, and Node's bundled Mozilla CA store when the App
 * holds `runtime:net`.
 */
export function archive(dir = process.cwd()): Buffer {
	const sealed = join(dir, 'dist', 'ajo')
	const engine = join(dir, 'node_modules', 'ajo-engine')
	let manifest
	try { manifest = JSON.parse(readFileSync(join(sealed, 'manifest.json'), 'utf8')) }
	catch { throw new Error('dist/ajo/manifest.json is missing or invalid: seal the App with kit build') }
	const roots = manifest?.fs?.roots
	if (!strings(roots) || !strings(manifest.capabilities)) throw new Error('dist/ajo/manifest.json is not a sealed App manifest')
	let binary
	try { binary = readFileSync(join(engine, 'bin', 'ajo-engine')) }
	catch { throw new Error('ajo-engine is not installed: install the ajo-engine and ajo-engine-compiler pair') }

	const tree = new Map<string, Entry>()
	add(tree, 'bin/ajo-engine', { mode: 0o755, owner: 0, data: binary })
	const notices = 'usr/share/licenses/ajo-engine'
	for (const file of ['LICENSE', 'THIRD_PARTY.md']) add(tree, notices + '/' + file, { mode: 0o644, owner: 0, data: readFileSync(join(engine, file)) })
	copy(tree, join(engine, 'licenses'), notices + '/licenses')
	copy(tree, sealed, 'app')
	if (manifest.capabilities.includes('runtime:net')) {
		add(tree, 'etc/ssl/certs/ca-certificates.crt', { mode: 0o644, owner: 0, data: Buffer.from(rootCertificates.join('\n') + '\n') })
	}
	// Roots last and parents first: a root the packaged tree already holds would
	// hand the App a directory of root's files, so it is refused.
	for (const root of roots.toSorted()) {
		if (root === '/') continue
		if (!/^(?:\/[^/\0]+)+$/.test(root) || root.split('/').some(part => part === '.' || part === '..')) throw new Error('Invalid filesystem root in dist/ajo/manifest.json: ' + root)
		if (tree.has(root.slice(1))) throw new Error('A filesystem root cannot hold packaged files: ' + root)
		add(tree, root.slice(1), { mode: 0o755, owner: user })
	}

	const layer = tar(tree)
	const config = json({
		architecture: 'amd64',
		os: 'linux',
		config: {
			User: user + ':' + user,
			Env: ['NODE_ENV=production', ...(roots.includes('/ajo/data') ? ['AJO_DATA=/ajo/data'] : [])],
			Entrypoint: ['/bin/ajo-engine'],
			Cmd: ['/app'],
		},
		rootfs: { type: 'layers', diff_ids: [digest(layer)] },
	})
	const image = json({ schemaVersion: 2, mediaType: media.manifest, config: blob(media.config, config), layers: [blob(media.layer, layer)] })
	const index = json({ schemaVersion: 2, mediaType: media.index, manifests: [blob(media.manifest, image)] })

	const layout = new Map<string, Entry>()
	for (const data of [layer, config, image]) add(layout, 'blobs/sha256/' + digest(data).slice(7), { mode: 0o644, owner: 0, data })
	add(layout, 'index.json', { mode: 0o644, owner: 0, data: index })
	add(layout, 'oci-layout', { mode: 0o644, owner: 0, data: json({ imageLayoutVersion: '1.0.0' }) })
	return tar(layout)
}
