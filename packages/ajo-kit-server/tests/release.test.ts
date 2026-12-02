import { spawnSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { existsSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { asset, image, immutable, latest, manifest, releases, resolve } from '../src/host/release.ts'

const tag = 'hostimage-0123456789abcdef'
const payload = Buffer.from('a raw HostImage\n'.repeat(1000))

let dir: string
let allowed: string
let key: string
/** What the fake channel serves, by URL. */
let served: Record<string, Buffer | string>
let fetched: string[]

const run = (command: string, args: string[], input?: Buffer | string) => {
	const result = spawnSync(command, args, { input })
	if (result.status !== 0) throw new Error(`${command}: ${result.stderr}`)
	return result.stdout
}
const sha = (bytes: Buffer | string) => createHash('sha256').update(bytes).digest('hex')

const listing = `format\tajo.hostimage.manifest/v3\nrelease\t${tag}\nhost_contract\t1\nadmin_contract\t1\nsource_date_epoch\t1789522324\npackage\tbusybox\t1.37.0-r30\nresult\tpass\n`

/** Serves a release signed by `key` in `namespace`: its checksums name `assets` under `name`. */
function publish(sums?: string, namespace = 'ajo-release', compressed = run('bzip2', ['-c'], payload), listed = listing) {
	const files: Record<string, Buffer | string> = { 'image.raw.bz2': compressed, 'admin.oci': 'admin', 'manifest.tsv': listed, 'inputs.lock': 'inputs' }
	const text = sums ?? Object.entries(files).map(([name, bytes]) => `${sha(bytes)}  ${tag}/${name}\n`).join('')
	writeFileSync(join(dir, 'checksums.sha256'), text)
	rmSync(join(dir, 'checksums.sha256.sig'), { force: true })
	run('ssh-keygen', ['-q', '-Y', 'sign', '-f', key, '-n', namespace, join(dir, 'checksums.sha256')])
	const signature = readFileSync(join(dir, 'checksums.sha256.sig'))
	served = {
		[`${releases}/latest/download/checksums.sha256`]: text,
		[`${releases}/latest/download/checksums.sha256.sig`]: signature,
		[`${releases}/download/${tag}/checksums.sha256`]: text,
		[`${releases}/download/${tag}/checksums.sha256.sig`]: signature,
		...Object.fromEntries(Object.entries(files).map(([name, bytes]) => [`${releases}/download/${tag}/${name}`, bytes])),
	}
}

const fetch = vi.fn(async (url: string) => {
	fetched.push(url)
	return url in served ? new Response(served[url]) : new Response('not found', { status: 404 })
}) as unknown as typeof globalThis.fetch
/** The served release is the oldest one accepted, whatever the package pins. */
const channel = () => ({ report: () => {}, fetch, signers: allowed, oldest: 1789522324 })

beforeEach(() => {
	dir = mkdtempSync(join(tmpdir(), 'ajo-release-'))
	vi.stubEnv('XDG_CACHE_HOME', join(dir, 'cache'))
	key = join(dir, 'key')
	run('ssh-keygen', ['-q', '-t', 'ed25519', '-N', '', '-C', 'test', '-f', key])
	allowed = join(dir, 'allowed_signers')
	writeFileSync(allowed, `release@ajo.dev namespaces="ajo-release" ${readFileSync(key + '.pub', 'utf8').split(' ').slice(0, 2).join(' ')}\n`)
	fetched = []
	publish()
})
afterEach(() => {
	vi.unstubAllEnvs()
	rmSync(dir, { recursive: true, force: true })
})

const cached = () => join(dir, 'cache', 'ajo', 'releases', tag, 'image.raw')

describe('resolve', () => {
	it('gives the tag the signed file names, the checksum of each asset and the versioned image URL, fetching no image', async () => {
		const sums = Object.fromEntries(['image.raw.bz2', 'admin.oci', 'manifest.tsv', 'inputs.lock'].map(name => [name, sha(served[`${releases}/download/${tag}/${name}`])]))
		expect(await resolve(undefined, channel())).toEqual({ tag, sums, url: `${releases}/download/${tag}/image.raw.bz2` })
		expect(fetched).toEqual([`${releases}/latest/download/checksums.sha256`, `${releases}/latest/download/checksums.sha256.sig`])
		expect(existsSync(join(dir, 'cache', 'ajo', 'releases', tag))).toBe(false)
	})
})

describe('image', () => {
	it('verifies the latest release once and fetches its image by tag into the cache', async () => {
		const found = await image(undefined, channel())
		expect(found).toEqual({ tag, file: cached() })
		expect(readFileSync(cached())).toEqual(payload)
		expect(fetched).toEqual([
			`${releases}/latest/download/checksums.sha256`,
			`${releases}/latest/download/checksums.sha256.sig`,
			`${releases}/download/${tag}/manifest.tsv`,
			`${releases}/download/${tag}/image.raw.bz2`,
		])
		expect(readdirSync(join(dir, 'cache', 'ajo', 'releases', tag))).toEqual(['image.raw'])
	})

	it('refuses a latest release older than the oldest one the package accepts, before fetching its image', async () => {
		await expect(image(undefined, { ...channel(), oldest: 1789522325 })).rejects.toMatchObject({
			code: 'image_unverified', message: expect.stringContaining(`The latest release, ${tag}, is older than this ajo-kit-server accepts`),
		})
		expect(fetched.some(url => url.endsWith('image.raw.bz2'))).toBe(false)
		expect(await image(undefined, { ...channel(), oldest: 1789522324 })).toEqual({ tag, file: cached() })
	})

	it('holds a latest release to the first public release the package pins when the channel sets no oldest', async () => {
		await expect(image(undefined, { ...channel(), oldest: undefined })).rejects.toMatchObject({
			code: 'image_unverified', message: expect.stringContaining('source_date_epoch 1789522324, oldest 1790737978'),
		})
	})

	it('reuses a cached tag without the network, and resolves a missing one by its versioned URL', async () => {
		await image(undefined, channel())
		fetched = []
		expect(await image(tag, channel())).toEqual({ tag, file: cached() })
		expect(fetched).toEqual([])
		rmSync(cached())
		await image(tag, channel())
		expect(fetched).toEqual([
			`${releases}/download/${tag}/checksums.sha256`,
			`${releases}/download/${tag}/checksums.sha256.sig`,
			`${releases}/download/${tag}/image.raw.bz2`,
		])
	})

	it('refuses before any request while the package pins no release key', async () => {
		writeFileSync(allowed, '# The HostImage release signing key, one line.\n')
		await expect(image(undefined, channel())).rejects.toMatchObject({ code: 'image_unverified', message: expect.stringContaining('pins no release key') })
		expect(fetched).toEqual([])
	})

	it('refuses changed checksums, another namespace and a key the file does not pin', async () => {
		served[`${releases}/latest/download/checksums.sha256`] += '\n'
		await expect(image(undefined, channel())).rejects.toMatchObject({ code: 'image_unverified' })

		publish(undefined, 'file')
		await expect(image(undefined, channel())).rejects.toMatchObject({ code: 'image_unverified', message: expect.stringContaining('does not verify') })

		publish()
		run('ssh-keygen', ['-q', '-t', 'ed25519', '-N', '', '-C', 'other', '-f', join(dir, 'other')])
		writeFileSync(allowed, `release@ajo.dev namespaces="ajo-release" ${readFileSync(join(dir, 'other.pub'), 'utf8').split(' ').slice(0, 2).join(' ')}\n`)
		await expect(image(undefined, channel())).rejects.toMatchObject({ code: 'image_unverified' })
		expect(fetched.some(url => url.endsWith('image.raw.bz2'))).toBe(false)
	})

	it('refuses a signed file that names other assets or another tag than asked for', async () => {
		const good = served[`${releases}/latest/download/checksums.sha256`] as string
		publish(good.replace('/admin.oci', '/other.oci'))
		await expect(image(undefined, channel())).rejects.toMatchObject({ code: 'image_unverified', message: expect.stringContaining('does not name') })
		publish(good.replaceAll(tag, 'hostimage-other'))
		served[`${releases}/download/${tag}/checksums.sha256`] = served[`${releases}/latest/download/checksums.sha256`]
		served[`${releases}/download/${tag}/checksums.sha256.sig`] = served[`${releases}/latest/download/checksums.sha256.sig`]
		await expect(image(tag, channel())).rejects.toMatchObject({ code: 'image_unverified' })
	})

	it('keeps nothing of an image that does not match its signed checksum', async () => {
		served[`${releases}/download/${tag}/image.raw.bz2`] = run('bzip2', ['-c'], 'another image')
		await expect(image(undefined, channel())).rejects.toMatchObject({ code: 'image_unverified', message: expect.stringContaining('does not match') })
		expect(existsSync(cached())).toBe(false)
		expect(readdirSync(join(dir, 'cache', 'ajo', 'releases', tag))).toEqual([])
	})

	it('reports an unreachable channel as provider_failed, never as a missing release', async () => {
		const failing = vi.fn(async () => { throw new TypeError('fetch failed') }) as unknown as typeof globalThis.fetch
		await expect(image(undefined, { report: () => {}, fetch: failing, signers: allowed })).rejects.toMatchObject({ code: 'provider_failed' })
		delete served[`${releases}/latest/download/checksums.sha256.sig`]
		await expect(image(undefined, channel())).rejects.toMatchObject({ code: 'provider_failed', message: expect.stringContaining('HTTP 404') })
	})
})

describe('manifest', () => {
	it('gives the admin contract and the source time the signed manifest names', async () => {
		expect(await manifest(undefined, channel())).toMatchObject({ tag, contract: 1, epoch: 1789522324 })
		expect(fetched.at(-1)).toBe(`${releases}/download/${tag}/manifest.tsv`)
	})

	it('refuses a manifest that does not match its signed checksum', async () => {
		served[`${releases}/download/${tag}/manifest.tsv`] = listing.replace('admin_contract\t1', 'admin_contract\t2')
		await expect(manifest(undefined, channel())).rejects.toMatchObject({ code: 'image_unverified', message: expect.stringContaining('does not match') })
	})

	it('refuses a signed manifest that names another release, or a missing, repeated or malformed field', async () => {
		for (const text of [
			listing.replace(`release\t${tag}`, 'release\thostimage-other'),
			listing.replace('admin_contract\t1\n', ''),
			listing + 'admin_contract\t2\n',
			listing.replace('source_date_epoch\t1789522324', 'source_date_epoch\tsoon'),
		]) {
			publish(undefined, 'ajo-release', undefined, text)
			await expect(manifest(undefined, channel())).rejects.toMatchObject({ code: 'image_unverified' })
		}
	})
})

describe('latest', () => {
	it('gives the latest release with its manifest, at or above the oldest one the package accepts', async () => {
		expect(await latest({ ...channel(), oldest: 1789522324 })).toMatchObject({ tag, epoch: 1789522324 })
		await expect(latest({ ...channel(), oldest: 1789522325 })).rejects.toMatchObject({ code: 'image_unverified' })
	})
})

describe('immutable', () => {
	const api = `${releases.replace('https://github.com/', 'https://api.github.com/repos/')}/tags/${tag}`

	it('accepts a release GitHub serves as immutable, by its tag', async () => {
		served[api] = JSON.stringify({ tag_name: tag, draft: false, immutable: true })
		await immutable(tag, channel())
		expect(fetched).toEqual([`https://api.github.com/repos/cristianfalcone/ajo-releases/releases/tags/${tag}`])
	})

	it('refuses a release that is not immutable, another tag or an answer it cannot read, and reports an unreachable API as provider_failed', async () => {
		for (const body of [{ tag_name: tag, immutable: false }, { tag_name: tag }, { tag_name: 'hostimage-other', immutable: true }]) {
			served[api] = JSON.stringify(body)
			await expect(immutable(tag, channel())).rejects.toMatchObject({ code: 'image_unverified', message: expect.stringContaining('as immutable') })
		}
		served[api] = 'not json'
		await expect(immutable(tag, channel())).rejects.toMatchObject({ code: 'image_unverified' })
		delete served[api]
		await expect(immutable(tag, channel())).rejects.toMatchObject({ code: 'provider_failed', message: expect.stringContaining('HTTP 404') })
	})
})

describe('asset', () => {
	it('downloads an asset by its versioned URL into a new file, and refuses one that does not match its signed checksum', async () => {
		const release = await resolve(undefined, channel())
		await asset(release, 'admin.oci', join(dir, 'admin.oci'), fetch)
		expect(readFileSync(join(dir, 'admin.oci'), 'utf8')).toBe('admin')
		expect(fetched.at(-1)).toBe(`${releases}/download/${tag}/admin.oci`)
		await expect(asset(release, 'admin.oci', join(dir, 'admin.oci'), fetch)).rejects.toMatchObject({ code: 'EEXIST' })
		served[`${releases}/download/${tag}/admin.oci`] = 'another admin'
		await expect(asset(release, 'admin.oci', join(dir, 'other.oci'), fetch)).rejects.toMatchObject({ code: 'image_unverified', message: 'admin.oci of ' + tag + ' does not match its signed checksum' })
	})
})
