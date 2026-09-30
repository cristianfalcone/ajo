import { spawnSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { closeSync, constants, fstatSync, mkdirSync, mkdtempSync, openSync, readFileSync, renameSync, rmSync, writeFileSync, writeSync } from 'node:fs'
import { homedir } from 'node:os'
import { isAbsolute, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { failure } from '../upload.ts'

// The HostImage releases: resolve the latest one once, check its signature
// against the release key this package pins, and from then on fetch only that
// tag's versioned assets into a cache shared by every host of this machine.

/** The public artifacts repository's releases. */
export const releases = 'https://github.com/cristianfalcone/ajo-releases/releases'
/** The release key, pinned beside this package: `release@ajo.dev` in the `ajo-release` namespace. */
const signers = fileURLToPath(new URL('../../allowed_signers', import.meta.url))
/**
 * The oldest release a new host boots: the `source_date_epoch` of the latest
 * release when this package was published. A latest release below it is refused.
 * 0 until the first release exists: before this package is published, the
 * release step sets it here to the `source_date_epoch` line of that release's
 * signed manifest.tsv.
 */
const oldest = 0

const assets = ['image.raw.bz2', 'admin.oci', 'manifest.tsv', 'inputs.lock']
/** A release tag. */
export const tagPattern = /^[a-z0-9][a-z0-9.-]{0,127}$/
const again = 'Check the connection to github.com, then run the command again'

/** How releases are fetched: the report and in-process test seams. */
export interface Channel {
	report: (line: string) => void
	fetch?: typeof globalThis.fetch
	signers?: string
	oldest?: number
}

/** `$XDG_CACHE_HOME/ajo` when that is an absolute path, else `~/.cache/ajo`. */
export function cache() {
	const base = process.env.XDG_CACHE_HOME
	return join(base && isAbsolute(base) ? base : join(homedir(), '.cache'), 'ajo')
}

/** Streams `url` to `sink`, at most `limit` bytes within `ms`; any failure is `provider_failed`. */
async function download(url: string, limit: number, ms: number, sink: (chunk: Uint8Array) => void, fetch: typeof globalThis.fetch) {
	try {
		const response = await fetch(url, { signal: AbortSignal.timeout(ms) })
		if (!response.ok || !response.body) {
			await response.body?.cancel()
			throw failure('provider_failed', `${url} answered HTTP ${response.status}`, again)
		}
		let size = 0
		for await (const chunk of response.body) {
			size += chunk.length
			if (size > limit) throw failure('provider_failed', `${url} is larger than ${limit} bytes`, again)
			sink(chunk)
		}
	} catch (error) {
		if ((error as { code?: string }).code === 'provider_failed') throw error
		throw failure('provider_failed', `Cannot download ${url}: ${error instanceof Error ? error.message : error}`, again)
	}
}

/** A small file of at most 64 KiB. */
async function small(url: string, fetch: typeof globalThis.fetch) {
	const chunks: Uint8Array[] = []
	await download(url, 65536, 30_000, chunk => chunks.push(chunk), fetch)
	return Buffer.concat(chunks)
}

const text = async (url: string, fetch: typeof globalThis.fetch) => (await small(url, fetch)).toString('utf8')
const sha256 = (bytes: Uint8Array) => createHash('sha256').update(bytes).digest('hex')
const stop = 'Stop: do not use this release; report it to its publisher'
const refused = (what: string, tag: string) => failure('image_unverified', `${what} of ${tag} does not match its signed checksum`, stop)

/** The image of a cached release: a regular file of this user that others cannot write. */
function cached(file: string) {
	let fd
	try { fd = openSync(file, constants.O_RDONLY | constants.O_NOFOLLOW) } catch (error) {
		if ((error as NodeJS.ErrnoException).code === 'ENOENT') return false
		throw error
	}
	try {
		const stat = fstatSync(fd)
		if (stat.isFile() && stat.uid === process.getuid!() && !(stat.mode & 0o022)) return true
	} finally { closeSync(fd) }
	throw failure('image_unverified', `${file} must be a file of yours that others cannot write`, `Remove ${file}, then run the command again`)
}

/** The pinned release key file; refused while it pins no key. */
function pinned(channel: Channel) {
	const allowed = channel.signers ?? signers
	if (!readFileSync(allowed, 'utf8').split('\n').some(line => line.trim() && !line.startsWith('#'))) {
		throw failure('image_unverified', `This ajo-kit-server pins no release key in ${allowed}, so it cannot verify a HostImage`,
			'Use an ajo-kit-server release that pins the HostImage release key')
	}
	return allowed
}

/**
 * The release `tag`, or the latest one when `tag` is undefined:
 * `checksums.sha256` and its signature are verified with `ssh-keygen -Y verify`
 * against the pinned key and the tag comes from inside the signed file. Gives
 * the tag, the signed SHA-256 of each asset and the versioned URL of its
 * `image.raw.bz2`; only versioned URLs are used from then on.
 */
export async function resolve(tag: string | undefined, channel: Channel) {
	const fetch = channel.fetch ?? globalThis.fetch
	const allowed = pinned(channel)
	const from = tag === undefined ? `${releases}/latest/download` : `${releases}/download/${tag}`
	const sums = await text(`${from}/checksums.sha256`, fetch)
	const signature = await text(`${from}/checksums.sha256.sig`, fetch)
	mkdirSync(join(cache(), 'releases'), { recursive: true, mode: 0o700 })
	const work = mkdtempSync(join(cache(), 'releases', '.verify-'))
	try {
		const file = join(work, 'checksums.sha256.sig')
		writeFileSync(file, signature, { mode: 0o600, flag: 'wx' })
		const verify = spawnSync('ssh-keygen', ['-Y', 'verify', '-f', allowed, '-I', 'release@ajo.dev', '-n', 'ajo-release', '-s', file],
			{ input: sums, encoding: 'utf8' })
		if (verify.status !== 0) {
			throw failure('image_unverified', `The signature of ${from}/checksums.sha256 does not verify against ${allowed}: ${(verify.stderr || verify.error?.message || '').trim()}`,
				'Stop: do not boot this image; report the release to its publisher')
		}
	} finally { rmSync(work, { recursive: true, force: true }) }

	// Four lines `<sha256>  <tag>/<asset>`, in the build's order, all under one tag.
	const lines = sums.split('\n')
	const found = /^[0-9a-f]{64} {2}([^/]+)\//.exec(lines[0])?.[1] ?? ''
	if (!tagPattern.test(found) || (tag !== undefined && found !== tag) || lines.length !== assets.length + 1 || lines[assets.length] !== ''
		|| !assets.every((asset, i) => /^[0-9a-f]{64}$/.test(lines[i].slice(0, 64)) && lines[i].slice(64) === `  ${found}/${asset}`)) {
		throw failure('image_unverified', `${from}/checksums.sha256 does not name the assets of ${tag ?? 'one release'}`,
			'Stop: do not boot this image; report the release to its publisher')
	}
	const signed: Record<string, string> = Object.fromEntries(assets.map((asset, i) => [asset, lines[i].slice(0, 64)]))
	return { tag: found, sums: signed, url: `${releases}/download/${found}/image.raw.bz2` }
}

/** A verified release: its tag and the signed SHA-256 of each asset. */
export type Release = Awaited<ReturnType<typeof resolve>>

/**
 * The release `tag`, or the latest one, with what its signed `manifest.tsv`
 * says: the host contract its admin requires, and its source commit's time,
 * which orders releases.
 */
export async function manifest(tag: string | undefined, channel: Channel) {
	const release = await resolve(tag, channel)
	const bytes = await small(`${releases}/download/${release.tag}/manifest.tsv`, channel.fetch ?? globalThis.fetch)
	if (sha256(bytes) !== release.sums['manifest.tsv']) throw refused('manifest.tsv', release.tag)
	const lines = bytes.toString('utf8').split('\n')
	const field = (key: string, pattern: RegExp) => {
		const found = lines.filter(line => line.startsWith(key + '\t')).map(line => line.slice(key.length + 1))
		if (found.length === 1 && pattern.test(found[0])) return found[0]
		throw failure('image_unverified', `manifest.tsv of ${release.tag} has no valid ${key}`, stop)
	}
	if (field('release', tagPattern) !== release.tag) throw failure('image_unverified', `manifest.tsv of ${release.tag} names another release`, stop)
	return { ...release, contract: Number(field('admin_contract', /^[1-9][0-9]{0,8}$/)), epoch: Number(field('source_date_epoch', /^(?:0|[1-9][0-9]{0,11})$/)) }
}

/** The latest release for a new host, with its manifest; one older than the package's `oldest` is refused. */
export async function latest(channel: Channel) {
	const release = await manifest(undefined, channel)
	const floor = channel.oldest ?? oldest
	if (release.epoch < floor) {
		throw failure('image_unverified', `The latest release, ${release.tag}, is older than this ajo-kit-server accepts (source_date_epoch ${release.epoch}, oldest ${floor})`, stop)
	}
	return release
}

/**
 * Refuses the release `tag` unless GitHub serves it as immutable: its assets
 * and tag can no longer change, so a provider that downloads its versioned
 * URL itself gets the bytes published beside the signature.
 */
export async function immutable(tag: string, channel: Channel) {
	const api = `${releases.replace('https://github.com/', 'https://api.github.com/repos/')}/tags/${tag}`
	const body = await text(api, channel.fetch ?? globalThis.fetch)
	let value
	try { value = JSON.parse(body) } catch {}
	if (value?.tag_name !== tag || value.immutable !== true) {
		throw failure('image_unverified', `GitHub does not serve the release ${tag} as immutable, so the image a provider downloads could change`, stop)
	}
}

/** Downloads the asset `name` of `release` into `file`, which must not exist, and checks it against its signed checksum. */
export async function asset(release: Release, name: string, file: string, fetch = globalThis.fetch) {
	const fd = openSync(file, 'wx', 0o600)
	const hash = createHash('sha256')
	try {
		await download(`${releases}/download/${release.tag}/${name}`, 1 << 30, 30 * 60_000, chunk => {
			hash.update(chunk)
			writeSync(fd, chunk)
		}, fetch)
	} finally { closeSync(fd) }
	if (hash.digest('hex') !== release.sums[name]) throw refused(name, release.tag)
}

/**
 * The raw HostImage of `tag`, or of the latest release, never older than
 * `oldest`, when `tag` is undefined: the release is resolved and verified
 * once, and its image fetched by that tag, checked and decompressed once into
 * `~/.cache/ajo/releases/<tag>/image.raw`.
 */
export async function image(tag: string | undefined, channel: Channel) {
	const fetch = channel.fetch ?? globalThis.fetch
	pinned(channel)
	if (tag !== undefined && cached(join(cache(), 'releases', tag, 'image.raw'))) return { tag, file: join(cache(), 'releases', tag, 'image.raw') }

	const release = tag === undefined ? await latest(channel) : await resolve(tag, channel)
	const found = release.tag
	const folder = join(cache(), 'releases', found)
	const raw = join(folder, 'image.raw')
	if (cached(raw)) return { tag: found, file: raw }

	channel.report(`○ Download HostImage ${found}`)
	mkdirSync(folder, { recursive: true, mode: 0o700 })
	const temp = mkdtempSync(join(folder, '.download-'))
	try {
		const compressed = join(temp, 'image.raw.bz2')
		await asset(release, 'image.raw.bz2', compressed, fetch)
		const out = openSync(join(temp, 'image.raw'), 'wx', 0o644)
		let unpacked
		try { unpacked = spawnSync('bzip2', ['-dc', compressed], { stdio: ['ignore', out, 'pipe'], encoding: 'utf8' }) }
		finally { closeSync(out) }
		if (unpacked.status !== 0) throw failure('image_unverified', `bzip2 cannot decompress image.raw.bz2 of ${found}: ${(unpacked.stderr || unpacked.error?.message || '').trim()}`, `Free disk space in ${folder}, then run the command again`)
		renameSync(join(temp, 'image.raw'), raw)
	} finally { rmSync(temp, { recursive: true, force: true }) }
	return { tag: found, file: raw }
}
