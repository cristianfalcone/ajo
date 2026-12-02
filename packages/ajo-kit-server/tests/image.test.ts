import { createHash } from 'node:crypto'
import { mkdirSync, mkdtempSync, rmSync, symlinkSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { rootCertificates } from 'node:tls'
import { afterEach, describe, expect, it } from 'vitest'
import { archive } from '../src/image.ts'

interface Member { mode: number; uid: number; gid: number; type: string; data: Buffer }

/** Reads a ustar archive, checking every header checksum and that nothing trails the end blocks. */
function untar(bytes: Buffer) {
	const members = new Map<string, Member>()
	let offset = 0
	for (;;) {
		const block = bytes.subarray(offset, offset + 512)
		if (block.every(byte => byte === 0)) break
		const text = (start: number, length: number) => block.subarray(start, start + length).toString().replace(/\0.*$/s, '')
		const number = (start: number, length: number) => parseInt(text(start, length), 8)
		const blank = Buffer.from(block); blank.fill(' ', 148, 156)
		expect(blank.reduce((sum, byte) => sum + byte, 0)).toBe(number(148, 8))
		expect(text(257, 6)).toBe('ustar')
		const prefix = text(345, 155)
		const name = (prefix ? prefix + '/' : '') + text(0, 100)
		const size = number(124, 12)
		expect(members.has(name)).toBe(false)
		members.set(name, { mode: number(100, 8), uid: number(108, 8), gid: number(116, 8), type: text(156, 1), data: bytes.subarray(offset + 512, offset + 512 + size) })
		offset += 512 + Math.ceil(size / 512) * 512
	}
	expect(bytes.length).toBe(offset + 1024)
	expect(bytes.subarray(offset).every(byte => byte === 0)).toBe(true)
	return members
}

/** Follows index.json to the one manifest, checking every blob against its digest. */
function image(bytes: Buffer) {
	const layout = untar(bytes)
	const blob = (descriptor: { digest: string; size: number }) => {
		const data = layout.get('blobs/sha256/' + descriptor.digest.slice(7))!.data
		expect(data.length).toBe(descriptor.size)
		expect('sha256:' + createHash('sha256').update(data).digest('hex')).toBe(descriptor.digest)
		return data
	}
	expect(JSON.parse(layout.get('oci-layout')!.data.toString())).toEqual({ imageLayoutVersion: '1.0.0' })
	const index = JSON.parse(layout.get('index.json')!.data.toString())
	expect(index).toMatchObject({ schemaVersion: 2, manifests: [{ mediaType: 'application/vnd.oci.image.manifest.v1+json' }] })
	expect(index.manifests).toHaveLength(1)
	const manifest = JSON.parse(blob(index.manifests[0]).toString())
	expect(manifest.layers).toHaveLength(1)
	expect(manifest.layers[0].mediaType).toBe('application/vnd.oci.image.layer.v1.tar')
	const config = JSON.parse(blob(manifest.config).toString())
	expect(config.rootfs).toEqual({ type: 'layers', diff_ids: [manifest.layers[0].digest] })
	return { layout, config, layer: untar(blob(manifest.layers[0])) }
}

describe('archive', () => {
	let dir: string | undefined
	afterEach(() => { if (dir) rmSync(dir, { recursive: true, force: true }); dir = undefined })

	function app(sealed: Record<string, unknown> = {}) {
		dir = mkdtempSync(join(tmpdir(), 'ajo-image-'))
		const files: Record<string, string> = {
			'node_modules/ajo-engine/bin/ajo-engine': 'engine',
			'node_modules/ajo-engine/LICENSE': 'license',
			'node_modules/ajo-engine/THIRD_PARTY.md': 'third party',
			'node_modules/ajo-engine/licenses/quickjs-MIT.txt': 'quickjs',
			'dist/ajo/manifest.json': JSON.stringify({ schema: 4, capabilities: [], fs: { roots: ['/ajo/data', '/ajo/origin'] }, ...sealed }),
			'dist/ajo/chunk-0.bin': 'bytecode',
			'dist/ajo/client/assets/index-a1b2c3.js': 'client',
		}
		for (const [path, text] of Object.entries(files)) {
			mkdirSync(dirname(join(dir, path)), { recursive: true })
			writeFileSync(join(dir, path), text, { mode: 0o600 })
		}
		return dir
	}

	it('writes the same bytes for the same input', () => {
		const root = app()
		expect(archive(root).equals(archive(root))).toBe(true)
	})

	it('writes one linux/amd64 image of the sealed App that runs the engine as 1000:1000', () => {
		const { layout, config, layer } = image(archive(app()))
		expect([...layout.keys()].filter(name => layout.get(name)!.type === '0')).toHaveLength(5)
		expect(config).toMatchObject({ os: 'linux', architecture: 'amd64' })
		expect(config.config).toEqual({
			User: '1000:1000',
			Env: ['NODE_ENV=production', 'AJO_DATA=/ajo/data'],
			Entrypoint: ['/bin/ajo-engine'],
			Cmd: ['/app'],
		})
		const summary = Object.fromEntries([...layer].map(([name, member]) => [name, [member.type, member.mode.toString(8), member.uid + ':' + member.gid]]))
		expect(summary).toEqual({
			'ajo': ['5', '755', '0:0'],
			'ajo/data': ['5', '755', '1000:1000'],
			'ajo/origin': ['5', '755', '1000:1000'],
			'app': ['5', '755', '0:0'],
			'app/chunk-0.bin': ['0', '644', '0:0'],
			'app/client': ['5', '755', '0:0'],
			'app/client/assets': ['5', '755', '0:0'],
			'app/client/assets/index-a1b2c3.js': ['0', '644', '0:0'],
			'app/manifest.json': ['0', '644', '0:0'],
			'bin': ['5', '755', '0:0'],
			'bin/ajo-engine': ['0', '755', '0:0'],
			'usr': ['5', '755', '0:0'],
			'usr/share': ['5', '755', '0:0'],
			'usr/share/licenses': ['5', '755', '0:0'],
			'usr/share/licenses/ajo-engine': ['5', '755', '0:0'],
			'usr/share/licenses/ajo-engine/LICENSE': ['0', '644', '0:0'],
			'usr/share/licenses/ajo-engine/THIRD_PARTY.md': ['0', '644', '0:0'],
			'usr/share/licenses/ajo-engine/licenses': ['5', '755', '0:0'],
			'usr/share/licenses/ajo-engine/licenses/quickjs-MIT.txt': ['0', '644', '0:0'],
		})
		expect(layer.get('bin/ajo-engine')!.data.toString()).toBe('engine')
		expect(layer.get('app/chunk-0.bin')!.data.toString()).toBe('bytecode')
	})

	it('adds the CA bundle only for an App holding runtime:net, and AJO_DATA only with its root', () => {
		const { config, layer } = image(archive(app({ capabilities: ['runtime:net'], fs: { roots: ['/srv'] } })))
		expect(config.config.Env).toEqual(['NODE_ENV=production'])
		expect(layer.get('srv')).toMatchObject({ type: '5', uid: 1000, gid: 1000 })
		expect(layer.get('etc/ssl/certs/ca-certificates.crt')!.data.toString()).toBe(rootCertificates.join('\n') + '\n')
	})

	it('splits a path over 100 bytes into the ustar prefix', () => {
		const root = app()
		const long = 'client/' + 'd'.repeat(90) + '/' + 'f'.repeat(90) + '.js'
		mkdirSync(dirname(join(root, 'dist/ajo', long)), { recursive: true })
		writeFileSync(join(root, 'dist/ajo', long), 'long')
		expect(image(archive(root)).layer.get('app/' + long)!.data.toString()).toBe('long')
	})

	it('refuses a symbolic link in the sealed App instead of following it', () => {
		const root = app()
		symlinkSync('/etc/passwd', join(root, 'dist/ajo/client/passwd'))
		expect(() => archive(root)).toThrow(/passwd is not a regular file or directory/)
	})

	it('refuses a name that an OCI layer reads as a whiteout', () => {
		const root = app()
		writeFileSync(join(root, 'dist/ajo/.wh.manifest.json'), '')
		expect(() => archive(root)).toThrow(/\.wh\./)
	})

	it('gives the App nested roots and roots below /app, and skips /', () => {
		const { layer } = image(archive(app({ fs: { roots: ['/app/data', '/ajo/data', '/', '/ajo'] } })))
		const owner = (name: string) => layer.get(name)!.uid + ':' + layer.get(name)!.gid
		expect(['app', 'app/data', 'ajo', 'ajo/data'].map(owner)).toEqual(['0:0', '1000:1000', '1000:1000', '1000:1000'])
		expect(layer.has('')).toBe(false)
	})

	it.each([
		['/app', /cannot hold packaged files: \/app$/],
		['/bin', /cannot hold packaged files: \/bin$/],
		['/usr/share/licenses/ajo-engine', /cannot hold packaged files/],
		['/bin/ajo-engine', /cannot hold packaged files/],
		['/bin/ajo-engine/data', /claim \/bin\/ajo-engine/],
		['/ajo/../etc', /Invalid filesystem root/],
		['ajo', /Invalid filesystem root/],
	])(
		'refuses the filesystem root %s', (root, error) => {
			expect(() => archive(app({ fs: { roots: [root] } }))).toThrow(error)
		})

	it('names a missing seal', () => {
		const root = app()
		rmSync(join(root, 'dist'), { recursive: true })
		expect(() => archive(root)).toThrow(/seal the App with kit build/)
	})

	it('names a missing engine', () => {
		const root = app()
		rmSync(join(root, 'node_modules'), { recursive: true })
		expect(() => archive(root)).toThrow(/ajo-engine is not installed/)
	})
})
