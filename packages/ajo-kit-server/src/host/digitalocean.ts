import { spawnSync } from 'node:child_process'
import { createHash, randomBytes } from 'node:crypto'
import { resolve4 } from 'node:dns/promises'
import { existsSync, mkdirSync, readdirSync, readFileSync, renameSync, rmSync, writeFileSync } from 'node:fs'
import { isIPv4 } from 'node:net'
import { join } from 'node:path'
import { setTimeout as sleep } from 'node:timers/promises'
import { failure } from '../upload.ts'
import { config, owned, secluded } from './ca.ts'
import { identity, missing, ready, type Until } from './ready.ts'
import * as local from './local.ts'
import { immutable, latest, tagPattern } from './release.ts'

// A DigitalOcean host: the HostImage imported as a custom image and one Droplet
// made from it, through the official doctl CLI and the token doctl keeps.
// host.json records each resource as soon as DigitalOcean names it, so create
// run again resumes, and kit host delete removes exactly what it recorded.
// Once the Droplet is active the image only costs storage, so create deletes it.

type Report = (line: string) => void

/** What `host.json` records for a DigitalOcean host, in the order create fills it. */
export interface DigitalOcean {
	provider: 'digitalocean'
	region: string
	/** The Droplet size slug when different from the default `s-1vcpu-1gb`. */
	size?: string
	/** The account's SSH key for the host's identity. */
	key?: number
	/** The release tag and the custom image made from it, imported or reused; null once create deleted it. */
	release?: string
	image?: number | null
	droplet?: number
	ssh?: { address: string; port: 22; identity: string }
}

/** The reference host, 1 vCPU and 1 GiB: DigitalOcean's Basic `s-1vcpu-1gb`. */
export const size = 's-1vcpu-1gb'
/** A DigitalOcean Droplet size slug, such as `s-1vcpu-1gb` or `s-1vcpu-512mb-10gb`. */
export const sizePattern = /^(?=.{3,64}$)[a-z][a-z0-9]*(?:-[a-z0-9]+)+$/
/** The region when `--region` names none. */
export const region = 'nyc3'
/** A region slug, such as `nyc3`. */
export const regionPattern = /^[a-z]{3}[0-9]$/

const hosts = () => join(config(), 'hosts')
const stages = [['provider', 'region'], ['key'], ['image', 'release'], ['droplet'], ['ssh']]
const object = (value: unknown): value is Record<string, any> => value !== null && typeof value === 'object' && !Array.isArray(value)
const id = (value: unknown): value is number => Number.isSafeInteger(value) && (value as number) > 0

/**
 * The DigitalOcean host recorded in `dir`, undefined when `dir` has no
 * `host.json`. Anything but a record kit host create wrote is refused.
 */
export function record(dir: string): DigitalOcean | undefined {
	const file = join(dir, 'host.json')
	let value
	try { value = JSON.parse(owned(file, true)) } catch (error) {
		if ((error as NodeJS.ErrnoException).code === 'ENOENT') return undefined
	}
	const keys = object(value) ? Object.keys(value).filter(key => key !== 'size').sort().join() : ''
	const stage = stages.findIndex((_, n) => stages.slice(0, n + 1).flat().sort().join() === keys)
	const ssh = value?.ssh
	if (stage >= 0 && value.provider === 'digitalocean' && regionPattern.test(value.region)
		&& (!('size' in value) || (typeof value.size === 'string' && sizePattern.test(value.size)))
		&& (stage < 1 || id(value.key))
		&& (stage < 2 || ((id(value.image) || (stage === 4 && value.image === null)) && typeof value.release === 'string' && tagPattern.test(value.release)))
		&& (stage < 3 || id(value.droplet))
		&& (stage < 4 || (object(ssh) && Object.keys(ssh).sort().join() === 'address,identity,port' && isIPv4(ssh.address)
			&& ssh.port === 22 && ssh.identity === join(dir, 'id_ed25519')))) return value
	throw failure('host_unknown', `${file} is not a DigitalOcean host record of kit host create, or not a private file of yours`,
		`Remove ${dir} if you no longer need it`)
}

/** Writes `host` as `dir`'s record in one step, so a crash leaves the previous one. */
function save(dir: string, host: DigitalOcean) {
	const file = join(dir, 'host.json')
	writeFileSync(file + '.new', JSON.stringify(host, null, '\t') + '\n', { mode: 0o600 })
	renameSync(file + '.new', file)
}

/**
 * Runs `doctl <args> --output json` and gives its document. A missing or
 * refused token is `provider_auth`; a resource DigitalOcean answers 404 for is
 * undefined when `absent` allows it; anything else is `provider_failed`.
 */
function doctl(args: string[], absent = false) {
	const run = spawnSync('doctl', [...args, '--output', 'json'], { encoding: 'utf8', timeout: 120_000, maxBuffer: 1 << 24 })
	let document
	try { document = JSON.parse(run.stdout || 'null') } catch {}
	if (run.status === 0 && !run.error) return document
	// With --output json, doctl prints its error as { "errors": [{ "detail" }] } on stdout.
	const detail = String(document?.errors?.[0]?.detail ?? (run.stderr || run.error?.message || `exit status ${run.status}`)).trim()
	const command = `doctl ${args.slice(0, 3).join(' ')}`
	// godo's errors read `<method> <url>: <status> (request "<id>") <message>`.
	if (/access token is required|: 40[13] /.test(detail)) {
		throw failure('provider_auth', `${command}: DigitalOcean refused the token: ${detail}`, 'doctl auth init, with a token that has read and write scope')
	}
	if (absent && /: 404 /.test(detail)) return undefined
	throw failure('provider_failed', `${command} failed: ${detail}`, 'Fix the error above, then run the command again')
}

/** The one object a doctl document lists. */
function one(document: unknown, what: string): Record<string, any> {
	if (Array.isArray(document) && document.length === 1 && object(document[0]) && id(document[0].id)) return document[0]
	throw failure('provider_failed', `doctl did not return one ${what}`, 'Run the command again')
}

/** Polls `step` every `seconds` until it gives a value, or undefined once `deadline` passes. */
async function poll<T>(deadline: number, seconds: number, step: () => Promise<T | undefined> | T | undefined) {
	for (;;) {
		const value = await step()
		if (value !== undefined || Date.now() > deadline) return value
		await sleep(seconds * 1000)
	}
}

/** Why `name` and a fresh name under it do not both resolve to `address` alone; undefined when they do. */
async function unresolved(name: string, address: string) {
	// A fresh label each time, so no resolver answers from a cached NXDOMAIN of the wildcard.
	for (const each of [name, `${randomBytes(6).toString('hex')}.${name}`]) {
		let answers: string[]
		try { answers = await resolve4(each) } catch (error) { return `${each}: ${(error as NodeJS.ErrnoException).code ?? error}` }
		if (answers.length === 0 || answers.some(answer => answer !== address)) return `${each} resolves to ${answers.join(', ') || 'nothing'}`
	}
	return undefined
}

/**
 * Creates or resumes the DigitalOcean host `name` in `asked` (or `region`):
 * verifies the latest release and that GitHub serves it as immutable, imports
 * its versioned image URL as a custom image (or reuses one with the same
 * signed checksum), creates the Droplet, prints and waits for the two A
 * records, then pins the host's SSH key from the list it serves over HTTPS and
 * reads the admin's claim link. The image is deleted once the Droplet is active.
 */
export async function create(name: string, asked: string | undefined, report: Report, askedSize?: string) {
	const tools = missing('doctl', 'ssh', 'ssh-keygen', 'ssh-keyscan')
	if (tools.includes('doctl')) {
		throw failure('provider_cli_missing', 'A DigitalOcean host needs doctl, DigitalOcean\'s CLI, on PATH',
			'Install doctl (https://docs.digitalocean.com/reference/doctl/how-to/install/), then doctl auth init')
	}
	if (tools.length) {
		throw failure('provider_cli_missing', `A DigitalOcean host needs the OpenSSH client: ${tools.join(', ')} is not on PATH`,
			'Install the OpenSSH client (on Debian and Ubuntu: sudo apt install openssh-client), then run the command again')
	}
	doctl(['account', 'get'])
	const dir = join(hosts(), name)
	// Checked before anything in it is read, and again once made: it holds the identity.
	if (existsSync(dir)) secluded(dir)
	let host = record(dir)
	if (host && asked !== undefined && asked !== host.region) {
		throw failure('usage', `${name} was created in ${host.region}, not ${asked}`, `pnpm kit host create --provider digitalocean --name ${name}`)
	}
	if (host && askedSize !== undefined && askedSize !== (host.size ?? size)) {
		throw failure('usage', `${name} was created with size ${host.size ?? size}, not ${askedSize}`, `pnpm kit host create --provider digitalocean --name ${name}`)
	}
	// Nothing is made, here or in the account, before a release verifies. DigitalOcean
	// downloads the image itself, so its release must be one whose assets cannot change.
	const release = host?.image === undefined ? await latest({ report }) : undefined
	if (release) await immutable(release.tag, { report })
	if (!host) {
		mkdirSync(dir, { recursive: true, mode: 0o700 })
		secluded(dir)
		host = { provider: 'digitalocean', region: asked ?? region, ...(askedSize && askedSize !== size ? { size: askedSize } : {}) }
		save(dir, host)
	}
	const key = identity(dir, name)

	if (host.key === undefined) {
		// DigitalOcean names a key by the MD5 of its blob; a crash after an import finds it again.
		const blob = Buffer.from(readFileSync(key + '.pub', 'utf8').split(' ')[1] ?? '', 'base64')
		const fingerprint = createHash('md5').update(blob).digest('hex').replace(/..(?!$)/g, '$&:')
		const found = doctl(['compute', 'ssh-key', 'get', fingerprint], true)
			?? doctl(['compute', 'ssh-key', 'import', name, '--public-key-file', key + '.pub'])
		host = { ...host, key: one(found, 'SSH key').id as number }
		save(dir, host)
	}

	if (host.image === undefined) {
		const { tag, sums, url } = release!
		const description = `sha256:${sums['image.raw.bz2']}`
		const images = doctl(['compute', 'image', 'list-user'])
		if (!Array.isArray(images)) throw failure('provider_failed', 'doctl compute image list-user did not return a list', 'Run the command again')
		const reused = images.find(image => object(image) && id(image.id) && image.description === description && image.status === 'available'
			&& Array.isArray(image.regions) && image.regions.includes(host!.region))
		report(reused ? `○ Reuse the image ${reused.id} of ${tag}` : `○ Import ${tag} into ${host.region}`)
		// The URL of the tag the signature named, never latest/: DigitalOcean fetches exactly that release.
		const image = reused ?? one(doctl(['compute', 'image', 'create', tag, '--image-url', url, '--region', host.region,
			'--image-description', description]), 'image')
		host = { ...host, release: tag, image: image.id }
		save(dir, host)
	}

	if (host.droplet === undefined) {
		let waiting = false
		const started = await poll(Date.now() + 30 * 60_000, 10, () => {
			const image = doctl(['compute', 'image', 'get', String(host!.image)], true)
			const found = image === undefined ? undefined : one(image, 'image')
			if (!found || found.error_message || !['NEW', 'pending', 'available'].includes(found.status)) {
				throw failure('provider_failed', `DigitalOcean could not import the image ${host!.image}: ${found?.error_message || (found ? `it is ${found.status}` : 'it no longer exists')}`,
					`pnpm kit host delete ${name}, then create it again`)
			}
			if (found.status === 'available') return true
			if (!waiting) report(`○ Waiting for DigitalOcean to import ${host!.release}`)
			waiting = true
			return undefined
		})
		if (!started) throw failure('host_timeout', `DigitalOcean did not import the image ${host.image} within 30 minutes`, 'Run the command again to keep waiting')
		const dropletSize = host.size ?? size
		report(`○ Create the Droplet ${name} (${dropletSize}, ${host.region})`)
		// Without --wait, so the Droplet is recorded as soon as it exists.
		const droplet = one(doctl(['compute', 'droplet', 'create', name, '--image', String(host.image), '--size', dropletSize, '--region', host.region,
			'--ssh-keys', String(host.key)]), 'Droplet')
		host = { ...host, droplet: droplet.id }
		save(dir, host)
	}

	let ssh = host.ssh
	if (ssh === undefined) {
		report('○ Waiting for the Droplet')
		const address = await poll(Date.now() + 10 * 60_000, 5, () => {
			const droplet = doctl(['compute', 'droplet', 'get', String(host!.droplet)], true)
			if (droplet === undefined) throw failure('host_unreachable', `The Droplet ${host!.droplet} of ${name} no longer exists`, `pnpm kit host delete ${name}, then create it again`)
			const found = one(droplet, 'Droplet')
			if (found.status === 'new') return undefined
			if (found.status !== 'active') throw failure('host_unreachable', `The Droplet ${host!.droplet} of ${name} is ${found.status}`, 'Power it on in DigitalOcean, then run the command again')
			const ip = Array.isArray(found.networks?.v4) ? found.networks.v4.find((net: any) => net?.type === 'public')?.ip_address : undefined
			return isIPv4(ip) ? ip as string : undefined
		})
		if (!address) throw failure('host_timeout', `The Droplet ${host.droplet} did not become active within 10 minutes`, 'Run the command again to keep waiting')
		ssh = { address, port: 22, identity: key }
		host = { ...host, ssh }
		save(dir, host)
	}

	// An active Droplet no longer needs its image; DigitalOcean: "Droplets you've created
	// from a custom image are not deleted when you delete the image from your account."
	// A failure only costs storage, and the next create or delete tries again.
	if (host.image != null) {
		let gone = false
		try { gone = discard(dir, host.image, report) } catch (error) {
			report(`○ Could not delete the image ${host.image}, which costs storage until kit host create or delete runs again: ${(error as Error).message}`)
		}
		if (gone) {
			host = { ...host, image: null }
			save(dir, host)
		}
	}

	const address = ssh.address
	const dns = [name, `*.${name}`].map(entry => ({ type: 'A' as const, name: entry, value: address }))
	report('○ Point these DNS records at the Droplet, at your DNS provider:')
	for (const entry of dns) report(`  ${entry.name} A ${entry.value}`)
	report('○ Waiting for DNS')
	let reason: string | undefined
	const resolved = await poll(Date.now() + 10 * 60_000, 10, async () => (reason = await unresolved(name, address)) === undefined ? true : undefined)
	const result = { release: host.release!, address, dns, admin: `https://${name}` }
	if (!resolved) {
		report(`○ DNS does not point at ${address} yet (${reason})`)
		return { ...result, state: 'waiting_dns' as const, claim: null }
	}

	const deadline = Date.now() + 10 * 60_000
	const until: Until = async step => {
		const value = await poll(deadline, 5, step)
		if (value === undefined) {
			throw failure('host_timeout', `${name} did not answer over HTTPS within 10 minutes`,
				'Run the command again to keep waiting; the host retries its first certificate until its name reaches it')
		}
		return value
	}
	const claim = await ready(name, ssh, join(dir, 'known_hosts'), {}, until, report)
	return { ...result, state: 'ready' as const, claim }
}

/**
 * Why another host directory of this machine keeps `image`: its record names
 * it and has no active Droplet yet, or its record cannot be read, so it might.
 * Undefined when none does.
 */
function sharing(dir: string, image: number) {
	for (const entry of readdirSync(hosts(), { withFileTypes: true })) {
		const other = join(hosts(), entry.name)
		if (!entry.isDirectory() || other === dir) continue
		let found
		try { found = record(other) } catch {
			// A local host's valid record names no DigitalOcean image.
			try { local.record(other); continue } catch {}
			return `the record of ${entry.name} cannot be read`
		}
		if (found?.image === image && found.ssh === undefined) return `the host ${entry.name} uses it`
	}
	return undefined
}

/** Deletes `image` unless another host keeps it; true once it is gone, also when it already was. */
function discard(dir: string, image: number, report: Report) {
	const kept = sharing(dir, image)
	if (kept) {
		report(`○ Kept the image ${image}: ${kept}`)
		return false
	}
	if (doctl(['compute', 'image', 'delete', String(image), '--force'], true) !== undefined) report(`○ Deleted the image ${image}`)
	return true
}

/**
 * Removes what create recorded for the host in `dir`: its Droplet, its SSH key
 * and its image, unless create deleted it or another host directory may use
 * it; then the directory.
 */
export async function remove(dir: string, host: DigitalOcean, report: Report) {
	if (missing('doctl').length) {
		throw failure('provider_cli_missing', 'Deleting a DigitalOcean host needs doctl on PATH', 'Install doctl (https://docs.digitalocean.com/reference/doctl/how-to/install/), then doctl auth init')
	}
	// Already gone (404) is removed; any other failure keeps the directory for another try.
	if (host.droplet !== undefined && doctl(['compute', 'droplet', 'delete', String(host.droplet), '--force'], true) !== undefined) report(`○ Deleted the Droplet ${host.droplet}`)
	if (host.key !== undefined && doctl(['compute', 'ssh-key', 'delete', String(host.key), '--force'], true) !== undefined) report(`○ Deleted the SSH key ${host.key}`)
	if (host.image != null) discard(dir, host.image, report)
	rmSync(dir, { recursive: true, force: true })
}
