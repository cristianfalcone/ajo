import { chmodSync, existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { create, record, remove, type DigitalOcean } from '../src/host/digitalocean.ts'
import * as release from '../src/host/release.ts'
import { fake, web } from './fakes.ts'

vi.mock('node:https', async importOriginal => (await import('./fakes.ts')).https(await importOriginal()))
vi.mock('node:timers/promises', () => ({ setTimeout: async () => {} }))
/** What DNS answers for a name: `answer` gives its addresses or throws its error. */
const dns = vi.hoisted(() => ({ answer: (_: string): string[] => [] }))
vi.mock('node:dns/promises', () => ({ resolve4: async (name: string) => dns.answer(name) }))
vi.mock('../src/host/release.ts', { spy: true })

const host = 'apps.example.com'
const address = '203.0.113.7'
const tag = 'hostimage-0123456789abcdef'
const checksum = 'c'.repeat(64)
const url = `${release.releases}/download/${tag}/image.raw.bz2`
const api = `https://api.github.com/repos/cristianfalcone/ajo-releases/releases/tags/${tag}`
// The host identity the fake ssh-keygen writes, and DigitalOcean's MD5 fingerprint of it.
const pub = 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIIN8XJ4DFTxifu1wZMvuYbKgsAikr7HpoFenz8hk7gFI apps.example.com'
const md5 = 'af:b8:a3:b6:77:36:ef:92:38:d5:81:29:33:8c:1f:80'
const hostKey = `${address} ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBy2ZNE3UKd5UthkVE26b3hFCp1v0p7vdd4Gxb5AhS0h`
const fingerprint = 'SHA256:' + 'k'.repeat(43)
const claimPath = '/claim/ajoinv_0123456789abcdef'

// doctl's --output json documents, in godo's field names; errors as doctl prints them with --output json.
const account = { droplet_limit: 10, floating_ip_limit: 3, email: 'owner@example.com', uuid: 'a1b2c3', email_verified: true, status: 'active', status_message: '' }
const key = { id: 11, name: host, fingerprint: md5, public_key: pub }
const image = (status: string, extra: object = {}) => ({ id: 7, name: tag, distribution: 'Unknown', regions: status === 'available' ? ['nyc3'] : [], created_at: '2026-09-28T10:00:00Z', description: `sha256:${checksum}`, status, type: 'custom', ...extra })
const droplet = (status: string) => ({
	id: 99, name: host, memory: 1024, vcpus: 1, disk: 25, status, size_slug: 's-1vcpu-1gb', created_at: '2026-09-28T10:05:00Z', volume_ids: [],
	...(status === 'active' ? { networks: { v4: [{ ip_address: '10.108.0.2', netmask: '255.255.240.0', gateway: '', type: 'private' }, { ip_address: address, netmask: '255.255.255.0', gateway: '203.0.113.1', type: 'public' }] } } : {}),
})
const error = (detail: string) => ({ out: JSON.stringify({ errors: [{ detail }] }), status: 1 })
const request = '(request "5d1c8f0e-8a8b-4a53-9c1e-0f6a1b2c3d4e")'
const notFound = (method: string, path: string) => error(`${method} https://api.digitalocean.com/v2/${path}: 404 ${request} The resource you were accessing could not be found.`)
const unauthorized = (path: string) => error(`GET https://api.digitalocean.com/v2/${path}: 401 ${request} Unable to authenticate you`)
const noToken = error("unable to initialize DigitalOcean api client: access token is required. (hint: run 'doctl auth init')")
const offline = error('Get "https://api.digitalocean.com/v2/account": dial tcp: lookup api.digitalocean.com: no such host')

let root: string
let hosts: string
let bin: string
let reports: string[]
/** What GitHub's API says of the release, by URL. */
let github: Record<string, object>
const report = (line: string) => reports.push(line)
const dir = () => join(hosts, host)

type Step = { args: string[]; out?: string; status?: number }
/** doctl on PATH plays `steps` in order: each call must be the next one's exact arguments; `called` gives what ran. */
function doctl(...steps: Step[]) {
	writeFileSync(join(root, 'queue.json'), JSON.stringify(steps.map(step => ({ ...step, args: [...step.args, '--output', 'json'] }))))
	writeFileSync(join(root, 'calls'), '')
}
const called = () => readFileSync(join(root, 'calls'), 'utf8').split('\n').slice(0, -1).map(line => JSON.parse(line).slice(0, -2).join(' '))
const left = () => JSON.parse(readFileSync(join(root, 'queue.json'), 'utf8')).length
const json = (value: unknown) => JSON.stringify(value)

/** The OpenSSH client: keygen writes `pub`, the fingerprint of any key is `fingerprint`, the Droplet presents `hostKey`, the admin's log holds `claimPath`. */
function openssh() {
	writeFileSync(join(bin, 'ssh-keygen'), `#!/bin/sh
case "$1" in
-q) for last; do :; done; printf 'private\\n' > "$last"; printf '%s\\n' '${pub}' > "$last.pub" ;;
-lf) printf '256 ${fingerprint} no comment (ED25519)\\n' ;;
esac
`, { mode: 0o755 })
	fake(bin, 'ssh-keyscan', hostKey + '\n')
	fake(bin, 'ssh', claimPath + '\n')
}

/** The host answers over HTTPS: its key list, the admin, and the claim page presenting the invitation. */
function serving() {
	web.answer = (options: { host: string; path: string }) => options.host !== host ? undefined
		: options.path === '/.well-known/ajo/host-keys' ? { status: 200, body: `ssh-ed25519 ${fingerprint}\n` }
			: options.path === claimPath ? { status: 200, body: json({ data: [{}, { invite: { role: 'owner', name: '' } }], head: {} }) }
				: { status: 200, body: '<!doctype html>' }
}

/** Writes a DigitalOcean record for `host`, as create leaves it at some step. */
function recorded(value: object) {
	mkdirSync(dir(), { recursive: true, mode: 0o700 })
	writeFileSync(join(dir(), 'host.json'), JSON.stringify(value), { mode: 0o600 })
	writeFileSync(join(dir(), 'id_ed25519'), 'private\n', { mode: 0o600 })
	writeFileSync(join(dir(), 'id_ed25519.pub'), pub + '\n')
}
const full = (): DigitalOcean => ({ provider: 'digitalocean', region: 'nyc3', key: 11, release: tag, image: 7, droplet: 99, ssh: { address, port: 22, identity: join(dir(), 'id_ed25519') } })
/** The record of a finished create, which deleted the image once the Droplet was active. */
const done = (): DigitalOcean => ({ ...full(), image: null })
/** Writes another host's DigitalOcean record, as its create left it. */
function other(name: string, value: object, mode = 0o600) {
	const path = join(hosts, name)
	mkdirSync(path, { recursive: true, mode: 0o700 })
	writeFileSync(join(path, 'host.json'), JSON.stringify(value), { mode })
	return path
}

beforeEach(() => {
	root = mkdtempSync(join(tmpdir(), 'ajo-digitalocean-'))
	hosts = join(root, 'config', 'ajo', 'hosts')
	bin = join(root, 'bin')
	mkdirSync(bin)
	reports = []
	vi.stubEnv('XDG_CONFIG_HOME', join(root, 'config'))
	vi.stubEnv('PATH', bin)
	writeFileSync(join(root, 'doctl.cjs'), `const fs = require('node:fs')
const queue = JSON.parse(fs.readFileSync(__dirname + '/queue.json', 'utf8'))
const args = process.argv.slice(2)
fs.appendFileSync(__dirname + '/calls', JSON.stringify(args) + '\\n')
const step = queue.shift()
fs.writeFileSync(__dirname + '/queue.json', JSON.stringify(queue))
if (!step || JSON.stringify(step.args) !== JSON.stringify(args)) {
	process.stdout.write(JSON.stringify({ errors: [{ detail: 'unexpected doctl call' }] }))
	process.exit(1)
}
process.stdout.write(step.out ?? '')
process.exit(step.status ?? 0)
`)
	writeFileSync(join(bin, 'doctl'), `#!/bin/sh\nexec '${process.execPath}' '${join(root, 'doctl.cjs')}' "$@"\n`, { mode: 0o755 })
	doctl()
	openssh()
	Object.assign(web, { answer: undefined, requests: [] })
	dns.answer = name => name === host || name.endsWith('.' + host) ? [address] : []
	vi.mocked(release.latest).mockResolvedValue({ tag, sums: { 'image.raw.bz2': checksum }, url, contract: 1, epoch: 1789522324 })
	github = { [api]: { tag_name: tag, immutable: true } }
	vi.stubGlobal('fetch', async (target: string) => target in github ? Response.json(github[target]) : new Response('not found', { status: 404 }))
})
afterEach(() => {
	vi.unstubAllEnvs()
	vi.unstubAllGlobals()
	vi.mocked(release.latest).mockReset()
	rmSync(root, { recursive: true, force: true })
})

describe('create, before anything is made', () => {
	it('needs doctl, then the OpenSSH client', async () => {
		rmSync(join(bin, 'doctl'))
		await expect(create(host, undefined, report)).rejects.toMatchObject({ code: 'provider_cli_missing', next: expect.stringContaining('doctl auth init') })
		writeFileSync(join(bin, 'doctl'), '#!/bin/sh\nexit 1\n', { mode: 0o755 })
		rmSync(join(bin, 'ssh-keyscan'))
		await expect(create(host, undefined, report)).rejects.toMatchObject({ code: 'provider_cli_missing', message: expect.stringContaining('OpenSSH client: ssh-keyscan') })
		expect(existsSync(hosts)).toBe(false)
	})

	it('needs a token doctl can use; an unreachable API is provider_failed, never an auth or a missing resource', async () => {
		for (const answer of [noToken, unauthorized('account')]) {
			doctl({ args: ['account', 'get'], ...answer })
			await expect(create(host, undefined, report)).rejects.toMatchObject({ code: 'provider_auth', next: expect.stringContaining('doctl auth init') })
		}
		doctl({ args: ['account', 'get'], ...offline })
		await expect(create(host, undefined, report)).rejects.toMatchObject({ code: 'provider_failed', message: expect.stringContaining('no such host') })
		expect(existsSync(hosts)).toBe(false)
	})

	it('verifies the release before it makes anything, here or in the account', async () => {
		vi.mocked(release.latest).mockRejectedValue(Object.assign(new Error('bad signature'), { code: 'image_unverified' }))
		doctl({ args: ['account', 'get'], out: json(account) })
		await expect(create(host, undefined, report)).rejects.toMatchObject({ code: 'image_unverified' })
		expect(called()).toEqual(['account get'])
		expect(release.latest).toHaveBeenCalled()
		expect(existsSync(dir())).toBe(false)
	})

	it('refuses a release GitHub does not serve as immutable, since DigitalOcean downloads its image itself', async () => {
		github[api] = { tag_name: tag, immutable: false }
		doctl({ args: ['account', 'get'], out: json(account) })
		await expect(create(host, undefined, report)).rejects.toMatchObject({ code: 'image_unverified', message: expect.stringContaining(`${tag} as immutable`) })
		expect(called()).toEqual(['account get'])
		expect(existsSync(dir())).toBe(false)
	})
})

/** What DigitalOcean answers to a create that makes everything, from the account check to the active Droplet. */
const fresh = (): Step[] => [
	{ args: ['account', 'get'], out: json(account) },
	{ args: ['compute', 'ssh-key', 'get', md5], ...notFound('GET', `account/keys/${md5}`) },
	{ args: ['compute', 'ssh-key', 'import', host, '--public-key-file', join(dir(), 'id_ed25519.pub')], out: json([key]) },
	// A snapshot, the same checksum in another region, and a failed import are not reused.
	{ args: ['compute', 'image', 'list-user'], out: json([{ id: 3, name: 'snap', regions: ['nyc3'], status: 'available', type: 'snapshot' },
		image('available', { id: 4, regions: ['ams3'] }), image('NEW', { id: 5, regions: ['nyc3'], error_message: 'download failed' })]) },
	{ args: ['compute', 'image', 'create', tag, '--image-url', url, '--region', 'nyc3', '--image-description', `sha256:${checksum}`], out: json([image('NEW')]) },
	{ args: ['compute', 'image', 'get', '7'], out: json([image('pending')]) },
	{ args: ['compute', 'image', 'get', '7'], out: json([image('available')]) },
	{ args: ['compute', 'droplet', 'create', host, '--image', '7', '--size', 's-1vcpu-1gb', '--region', 'nyc3', '--ssh-keys', '11'], out: json([droplet('new')]) },
	{ args: ['compute', 'droplet', 'get', '99'], out: json([droplet('new')]) },
	{ args: ['compute', 'droplet', 'get', '99'], out: json([droplet('active')]) },
	{ args: ['compute', 'image', 'delete', '7', '--force'] },
]

describe('create', () => {
	it('imports the signed tag by its versioned URL, creates the Droplet, waits for DNS and HTTPS, pins the key and reads the claim link', async () => {
		serving()
		doctl(...fresh())
		const outcome = await create(host, undefined, report)
		expect(called()).toHaveLength(11)
		expect(left()).toBe(0)
		expect(outcome).toEqual({
			release: tag, address, admin: `https://${host}`, state: 'ready', claim: `https://${host}${claimPath}`,
			dns: [{ type: 'A', name: host, value: address }, { type: 'A', name: `*.${host}`, value: address }],
		})
		expect(JSON.parse(readFileSync(join(dir(), 'host.json'), 'utf8'))).toEqual(done())
		expect(statSync(join(dir(), 'host.json')).mode & 0o777).toBe(0o600)
		expect(statSync(dir()).mode & 0o777).toBe(0o700)
		expect(readFileSync(join(dir(), 'known_hosts'), 'utf8')).toBe(hostKey + '\n')
		expect(record(dir())).toEqual(done())
		expect(reports).toEqual(expect.arrayContaining([`○ Import ${tag} into nyc3`, '○ Deleted the image 7', `  ${host} A ${address}`, `  *.${host} A ${address}`, `○ Pinned the SSH key ${fingerprint}`]))
		expect(reports.filter(line => line.startsWith('○ Waiting for DigitalOcean'))).toHaveLength(1)
		// WebPKI and DNS: no local root and no loopback lookup on a provider.
		expect(web.requests.every(options => options.ca === undefined && options.lookup === undefined)).toBe(true)
	})

	it('refuses a host directory others can enter before it reads or writes anything there, and goes on once it is mode 700', async () => {
		serving()
		// As a token recipe's mkdir -p leaves it.
		mkdirSync(join(dir(), 'tokens'), { recursive: true })
		chmodSync(dir(), 0o755)
		doctl({ args: ['account', 'get'], out: json(account) })
		await expect(create(host, undefined, report)).rejects.toMatchObject({ code: 'credential_missing', next: `chmod 700 ${dir()}` })
		expect(called()).toEqual(['account get'])
		expect(release.resolve).not.toHaveBeenCalled()
		expect(readdirSync(dir())).toEqual(['tokens'])
		chmodSync(dir(), 0o700)
		doctl(...fresh())
		expect(await create(host, undefined, report)).toMatchObject({ state: 'ready' })
		expect(record(dir())).toEqual(done())
	})

	it('deletes the image once the Droplet is active, and a resume never needs it again', async () => {
		serving()
		doctl(...fresh())
		await create(host, undefined, report)
		// The delete comes after DigitalOcean reports the Droplet active with its public address.
		expect(called().slice(-2)).toEqual(['compute droplet get 99', 'compute image delete 7 --force'])
		expect(record(dir())).toEqual(done())

		doctl({ args: ['account', 'get'], out: json(account) })
		expect(await create(host, undefined, report)).toMatchObject({ state: 'ready', release: tag })
		expect(left()).toBe(0)
		expect(called()).toEqual(['account get'])
	})

	it('keeps the image while another host records it without an active Droplet, and a later create deletes it', async () => {
		serving()
		const waiting = { provider: 'digitalocean', region: 'nyc3', key: 12, release: tag, image: 7, droplet: 98 }
		other('blog.example.com', waiting)
		doctl(...fresh().slice(0, -1))
		expect(await create(host, undefined, report)).toMatchObject({ state: 'ready' })
		expect(left()).toBe(0)
		expect(reports).toContain('○ Kept the image 7: the host blog.example.com uses it')
		expect(record(dir())).toEqual(full())

		// Once the other host's Droplet is active, this host's next create deletes the image.
		other('blog.example.com', { ...waiting, ssh: { address: '203.0.113.8', port: 22, identity: join(hosts, 'blog.example.com', 'id_ed25519') } })
		doctl(
			{ args: ['account', 'get'], out: json(account) },
			{ args: ['compute', 'image', 'delete', '7', '--force'], ...notFound('DELETE', 'images/7') },
		)
		expect(await create(host, undefined, report)).toMatchObject({ state: 'ready' })
		expect(left()).toBe(0)
		expect(record(dir())).toEqual(done())
	})

	it('warns when the image cannot be deleted, succeeds, and tries again on the next create', async () => {
		serving()
		doctl(...fresh().slice(0, -1), { args: ['compute', 'image', 'delete', '7', '--force'], ...offline })
		expect(await create(host, undefined, report)).toMatchObject({ state: 'ready', claim: `https://${host}${claimPath}` })
		expect(left()).toBe(0)
		expect(reports).toContainEqual(expect.stringMatching(/^○ Could not delete the image 7, which costs storage until kit host create or delete runs again: doctl compute image delete failed: .*no such host/))
		expect(record(dir())).toEqual(full())

		doctl(
			{ args: ['account', 'get'], out: json(account) },
			{ args: ['compute', 'image', 'delete', '7', '--force'] },
		)
		expect(await create(host, undefined, report)).toMatchObject({ state: 'ready' })
		expect(left()).toBe(0)
		expect(record(dir())).toEqual(done())
	})

	it('finds its SSH key again after a crash, and an auth failure there is never taken as no key', async () => {
		recorded({ provider: 'digitalocean', region: 'nyc3' })
		doctl(
			{ args: ['account', 'get'], out: json(account) },
			{ args: ['compute', 'ssh-key', 'get', md5], ...unauthorized(`account/keys/${md5}`) },
		)
		await expect(create(host, undefined, report)).rejects.toMatchObject({ code: 'provider_auth' })
		expect(JSON.parse(readFileSync(join(dir(), 'host.json'), 'utf8'))).toEqual({ provider: 'digitalocean', region: 'nyc3' })

		doctl(
			{ args: ['account', 'get'], out: json(account) },
			{ args: ['compute', 'ssh-key', 'get', md5], out: json([key]) },
			{ args: ['compute', 'image', 'list-user'], ...offline },
		)
		await expect(create(host, undefined, report)).rejects.toMatchObject({ code: 'provider_failed' })
		expect(left()).toBe(0)
		expect(JSON.parse(readFileSync(join(dir(), 'host.json'), 'utf8'))).toEqual({ provider: 'digitalocean', region: 'nyc3', key: 11 })
	})

	it('reuses an available image with the same signed checksum, and succeeds with waiting_dns while DNS points elsewhere', async () => {
		let now = 0
		vi.spyOn(Date, 'now').mockImplementation(() => now += 60_000)
		dns.answer = name => name === host ? [address] : ['198.51.100.9']
		doctl(
			{ args: ['account', 'get'], out: json(account) },
			{ args: ['compute', 'ssh-key', 'get', md5], ...notFound('GET', `account/keys/${md5}`) },
			{ args: ['compute', 'ssh-key', 'import', host, '--public-key-file', join(dir(), 'id_ed25519.pub')], out: json([key]) },
			{ args: ['compute', 'image', 'list-user'], out: json([image('available', { id: 8, regions: ['nyc3', 'ams3'] })]) },
			{ args: ['compute', 'image', 'get', '8'], out: json([image('available', { id: 8 })]) },
			{ args: ['compute', 'droplet', 'create', host, '--image', '8', '--size', 's-1vcpu-1gb', '--region', 'nyc3', '--ssh-keys', '11'], out: json([droplet('new')]) },
			{ args: ['compute', 'droplet', 'get', '99'], out: json([droplet('active')]) },
			{ args: ['compute', 'image', 'delete', '8', '--force'] },
		)
		const outcome = await create(host, undefined, report)
		expect(left()).toBe(0)
		expect(outcome).toMatchObject({ state: 'waiting_dns', claim: null, address })
		expect(reports).toContain(`○ Reuse the image 8 of ${tag}`)
		expect(reports.at(-1)).toMatch(/^○ DNS does not point at 203\.0\.113\.7 yet \([0-9a-f]{12}\.apps\.example\.com resolves to 198\.51\.100\.9\)$/)
		expect(record(dir())).toMatchObject({ image: null, droplet: 99, ssh: { address } })
		expect(web.requests).toEqual([])
		expect(existsSync(join(dir(), 'known_hosts'))).toBe(false)
	})

	it('resumes from the record: a recorded Droplet is never created again, and a ready host only reads its claim link', async () => {
		serving()
		const { ssh, ...made } = full()
		recorded(made)
		doctl(
			{ args: ['account', 'get'], out: json(account) },
			{ args: ['compute', 'droplet', 'get', '99'], out: json([droplet('active')]) },
			{ args: ['compute', 'image', 'delete', '7', '--force'] },
		)
		expect(await create(host, undefined, report)).toMatchObject({ state: 'ready', claim: `https://${host}${claimPath}` })
		expect(left()).toBe(0)
		expect(release.latest).not.toHaveBeenCalled()

		doctl({ args: ['account', 'get'], out: json(account) })
		rmSync(join(bin, 'ssh-keyscan.args'))
		const scanned = fake(bin, 'ssh-keyscan', hostKey + '\n')
		expect(await create(host, undefined, report)).toMatchObject({ state: 'ready' })
		expect(left()).toBe(0)
		expect(scanned()).toBeUndefined()
	})

	it('persists a custom --size across resume and refuses a different size', async () => {
		let now = 0
		vi.spyOn(Date, 'now').mockImplementation(() => now += 60_000)
		dns.answer = () => ['198.51.100.9']
		doctl(
			{ args: ['account', 'get'], out: json(account) },
			{ args: ['compute', 'ssh-key', 'get', md5], ...notFound('GET', `account/keys/${md5}`) },
			{ args: ['compute', 'ssh-key', 'import', host, '--public-key-file', join(dir(), 'id_ed25519.pub')], out: json([key]) },
			{ args: ['compute', 'image', 'list-user'], out: json([image('available', { id: 8, regions: ['sfo3'] })]) },
			{ args: ['compute', 'image', 'get', '8'], out: json([image('available', { id: 8, regions: ['sfo3'] })]) },
			{ args: ['compute', 'droplet', 'create', host, '--image', '8', '--size', 's-1vcpu-512mb-10gb', '--region', 'sfo3', '--ssh-keys', '11'], out: json([droplet('new')]) },
			{ args: ['compute', 'droplet', 'get', '99'], out: json([droplet('active')]) },
			{ args: ['compute', 'image', 'delete', '8', '--force'] },
		)
		const outcome = await create(host, 'sfo3', report, 's-1vcpu-512mb-10gb')
		expect(outcome.state).toBe('waiting_dns')
		expect(reports).toContain(`○ Create the Droplet ${host} (s-1vcpu-512mb-10gb, sfo3)`)
		expect(record(dir())).toMatchObject({ provider: 'digitalocean', region: 'sfo3', size: 's-1vcpu-512mb-10gb', droplet: 99 })

		doctl({ args: ['account', 'get'], out: json(account) })
		await expect(create(host, 'sfo3', report, 's-1vcpu-1gb')).rejects.toMatchObject({ code: 'usage', message: expect.stringContaining('s-1vcpu-512mb-10gb') })
		expect(left()).toBe(0)
	})

	it('keeps the recorded region, and stops on an import DigitalOcean could not finish', async () => {
		recorded({ provider: 'digitalocean', region: 'nyc3', key: 11, release: tag, image: 7 })
		doctl({ args: ['account', 'get'], out: json(account) })
		await expect(create(host, 'ams3', report)).rejects.toMatchObject({ code: 'usage', message: expect.stringContaining('nyc3') })

		doctl(
			{ args: ['account', 'get'], out: json(account) },
			{ args: ['compute', 'image', 'get', '7'], out: json([image('NEW', { error_message: 'The image URL could not be fetched' })]) },
		)
		await expect(create(host, 'nyc3', report)).rejects.toMatchObject({ code: 'provider_failed', message: expect.stringContaining('could not be fetched'), next: `pnpm kit host delete ${host}, then create it again` })
		doctl(
			{ args: ['account', 'get'], out: json(account) },
			{ args: ['compute', 'image', 'get', '7'], ...notFound('GET', 'images/7') },
		)
		await expect(create(host, undefined, report)).rejects.toMatchObject({ code: 'provider_failed', message: expect.stringContaining('no longer exists') })
		expect(left()).toBe(0)
	})

	it('refuses the host key when it is not the one the host lists over HTTPS', async () => {
		serving()
		recorded(done())
		fake(bin, 'ssh-keygen', `256 SHA256:${'m'.repeat(43)} no comment (ED25519)\n`)
		doctl({ args: ['account', 'get'], out: json(account) })
		await expect(create(host, undefined, report)).rejects.toMatchObject({ code: 'host_key_untrusted' })
		expect(existsSync(join(dir(), 'known_hosts'))).toBe(false)
	})
})

describe('record', () => {
	it('reads each step create records, exactly, private to this user', () => {
		expect(record(dir())).toBeUndefined()
		const { ssh, droplet, image, release: tagged, key: id, ...first } = full()
		for (const value of [first, { ...first, size: 's-1vcpu-512mb-10gb' }, { ...first, key: id }, { ...first, key: id, release: tagged, image }, { ...first, key: id, release: tagged, image, droplet }, full(), { ...full(), size: 's-1vcpu-512mb-10gb' }, done()]) {
			recorded(value)
			expect(record(dir())).toEqual(value)
		}
		const bad = [
			{ ...first, image }, { ...first, key: id, droplet }, { ...full(), provider: 'local' }, { ...full(), region: 'NYC3' }, { ...full(), size: 'BAD' }, { ...full(), size: 512 }, { ...full(), key: 0 },
			{ ...full(), image: '7' }, { ...first, key: id, release: tagged, image: null, droplet }, { ...full(), release: '../x' }, { ...full(), token: 'x' }, { ...full(), ssh: { ...ssh, port: 2222 } },
			{ ...full(), ssh: { ...ssh, address: 'apps.example.com' } }, { ...full(), ssh: { ...ssh, identity: '/tmp/key' } }, { ...full(), ssh: { ...ssh, user: 'root' } },
		]
		for (const value of bad) {
			recorded(value)
			expect(() => record(dir())).toThrow(expect.objectContaining({ code: 'host_unknown' }))
		}
		rmSync(join(dir(), 'host.json'))
		writeFileSync(join(dir(), 'host.json'), JSON.stringify(full()), { mode: 0o644 })
		expect(() => record(dir())).toThrow(expect.objectContaining({ code: 'host_unknown' }))
	})
})

describe('remove', () => {
	it('deletes the recorded Droplet, SSH key and image by ID, taking already gone as removed', async () => {
		recorded(full())
		doctl(
			{ args: ['compute', 'droplet', 'delete', '99', '--force'] },
			{ args: ['compute', 'ssh-key', 'delete', '11', '--force'], ...notFound('DELETE', 'account/keys/11') },
			{ args: ['compute', 'image', 'delete', '7', '--force'] },
		)
		await remove(dir(), full(), report)
		expect(left()).toBe(0)
		expect(reports).toEqual(['○ Deleted the Droplet 99', '○ Deleted the image 7'])
		expect(existsSync(dir())).toBe(false)
	})

	it('skips the image create already deleted', async () => {
		recorded(done())
		doctl(
			{ args: ['compute', 'droplet', 'delete', '99', '--force'] },
			{ args: ['compute', 'ssh-key', 'delete', '11', '--force'] },
		)
		await remove(dir(), done(), report)
		expect(left()).toBe(0)
		expect(called()).toEqual(['compute droplet delete 99 --force', 'compute ssh-key delete 11 --force'])
		expect(existsSync(dir())).toBe(false)
	})

	it('keeps an image another recorded host uses, and deletes only what the record names', async () => {
		const blog = other('blog.example.com', { provider: 'digitalocean', region: 'nyc3', key: 12, release: tag, image: 7 })
		const early = { provider: 'digitalocean' as const, region: 'nyc3', key: 11, release: tag, image: 7 }
		recorded(early)
		doctl({ args: ['compute', 'ssh-key', 'delete', '11', '--force'] })
		await remove(dir(), early, report)
		expect(called()).toEqual(['compute ssh-key delete 11 --force'])
		expect(existsSync(dir())).toBe(false)
		expect(existsSync(blog)).toBe(true)
	})

	it('keeps the image while another host\'s record cannot be read, since it may use it, and ignores a local host', async () => {
		const blog = other('blog.example.com', { provider: 'digitalocean', region: 'nyc3', key: 12, release: tag, image: 7 }, 0o644)
		const notes = join(hosts, 'notes.localhost')
		mkdirSync(notes, { recursive: true, mode: 0o700 })
		writeFileSync(join(notes, 'host.json'), JSON.stringify({ provider: 'local', release: tag, ssh: { address: '127.0.0.1', port: 2222, identity: join(notes, 'id_ed25519') } }), { mode: 0o600 })
		recorded(full())
		doctl(
			{ args: ['compute', 'droplet', 'delete', '99', '--force'] },
			{ args: ['compute', 'ssh-key', 'delete', '11', '--force'] },
		)
		await remove(dir(), full(), report)
		expect(called()).toEqual(['compute droplet delete 99 --force', 'compute ssh-key delete 11 --force'])
		expect(reports).toContain('○ Kept the image 7: the record of blog.example.com cannot be read')
		expect(existsSync(dir())).toBe(false)

		// A readable local host alone shares nothing: the image goes.
		rmSync(blog, { recursive: true })
		recorded(full())
		doctl(
			{ args: ['compute', 'droplet', 'delete', '99', '--force'] },
			{ args: ['compute', 'ssh-key', 'delete', '11', '--force'] },
			{ args: ['compute', 'image', 'delete', '7', '--force'] },
		)
		await remove(dir(), full(), report)
		expect(left()).toBe(0)
	})

	it('keeps the directory when DigitalOcean refuses the token or cannot be reached', async () => {
		recorded(full())
		doctl({ args: ['compute', 'droplet', 'delete', '99', '--force'], ...error(`Unable to delete Droplet 99: DELETE https://api.digitalocean.com/v2/droplets/99: 401 ${request} Unable to authenticate you`) })
		await expect(remove(dir(), full(), report)).rejects.toMatchObject({ code: 'provider_auth' })
		doctl({ args: ['compute', 'droplet', 'delete', '99', '--force'], ...offline })
		await expect(remove(dir(), full(), report)).rejects.toMatchObject({ code: 'provider_failed' })
		expect(existsSync(join(dir(), 'host.json'))).toBe(true)
	})
})
