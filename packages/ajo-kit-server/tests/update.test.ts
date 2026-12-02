import { spawnSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { update } from '../src/host/update.ts'
import { releases } from '../src/host/release.ts'

// kit host update through its real SSH path: deploy.sh runs, and a fake ssh and
// scp on PATH play the host, answering each remote command from files in `host`.

const older = 'hostimage-000000000000000a'
const newer = 'hostimage-000000000000000b'
const id = (n: number) => String(n).repeat(64)

let root: string
let host: string
let allowed: string
let key: string
let reports: string[]
let served: Record<string, Buffer | string>
let fetched: string[]

const run = (command: string, args: string[], input?: string) => {
	const result = spawnSync(command, args, { input })
	if (result.status !== 0) throw new Error(`${command}: ${result.stderr}`)
	return result.stdout
}
const sha = (bytes: Buffer | string) => createHash('sha256').update(bytes).digest('hex')

/** Serves the signed release `tag`, whose admin requires `contract`, from a commit made at `epoch`; `latest` also serves it as the latest. */
function publish(tag: string, epoch: number, contract = 1, latest = false) {
	const files: Record<string, string> = {
		'image.raw.bz2': 'image', 'admin.oci': `admin of ${tag}`, 'inputs.lock': 'inputs',
		'manifest.tsv': `format\tajo.hostimage.manifest/v3\nrelease\t${tag}\nhost_contract\t${contract}\nadmin_contract\t${contract}\nsource_date_epoch\t${epoch}\nresult\tpass\n`,
	}
	const sums = ['image.raw.bz2', 'admin.oci', 'manifest.tsv', 'inputs.lock'].map(name => `${sha(files[name])}  ${tag}/${name}\n`).join('')
	writeFileSync(join(root, 'checksums.sha256'), sums)
	rmSync(join(root, 'checksums.sha256.sig'), { force: true })
	run('ssh-keygen', ['-q', '-Y', 'sign', '-f', key, '-n', 'ajo-release', join(root, 'checksums.sha256')])
	const signature = readFileSync(join(root, 'checksums.sha256.sig'))
	const from = [`${releases}/download/${tag}`, ...(latest ? [`${releases}/latest/download`] : [])]
	for (const base of from) Object.assign(served, { [`${base}/checksums.sha256`]: sums, [`${base}/checksums.sha256.sig`]: signature })
	for (const [name, text] of Object.entries(files)) served[`${releases}/download/${tag}/${name}`] = text
}

const fetch = vi.fn(async (url: string) => {
	fetched.push(url)
	return url in served ? new Response(served[url]) : new Response('not found', { status: 404 })
}) as unknown as typeof globalThis.fetch

/**
 * What the fake host answers: its release record, the running admin's image ID, the admin release recorded,
 * the image ID of the admin its boot installed (null for none), and the deployment's lines.
 */
function state(options: { release?: string | null; running?: string; recorded?: [string, string]; shipped?: string | null; deploy?: string[]; ssh?: string } = {}) {
	const { release = older, running = id(1), recorded, shipped = id(1), deploy = ['app-deploy: url https://gp.test', 'app-deploy: succeeded ready v1790000000'] } = options
	writeFileSync(join(host, 'read'), (release === null ? '' : `release\t${release}\nhost_contract\t1\n`) + `running\t${running}\n`
		+ (recorded ? `admin_release\t${recorded[0]}\nadmin_image\t${recorded[1]}\n` : '') + (shipped === null ? '' : `shipped_image\t${shipped}\n`))
	writeFileSync(join(host, 'deploy'), deploy.map(line => line + '\n').join(''))
	if (options.ssh) writeFileSync(join(host, 'refuse'), options.ssh)
}

/** The remote commands the fake ssh ran, in order. */
const commands = () => existsSync(join(host, 'commands')) ? readFileSync(join(host, 'commands'), 'utf8').split('\0').slice(0, -1) : []

beforeEach(() => {
	root = mkdtempSync(join(tmpdir(), 'ajo-update-test-'))
	host = join(root, 'host')
	mkdirSync(host)
	reports = []
	served = {}
	fetched = []
	key = join(root, 'key')
	run('ssh-keygen', ['-q', '-t', 'ed25519', '-N', '', '-C', 'test', '-f', key])
	allowed = join(root, 'allowed_signers')
	writeFileSync(allowed, `release@ajo.dev namespaces="ajo-release" ${readFileSync(key + '.pub', 'utf8').split(' ').slice(0, 2).join(' ')}\n`)

	// ssh records each remote command and answers it; scp keeps what it sent.
	const bin = join(root, 'bin')
	mkdirSync(bin)
	writeFileSync(join(bin, 'ssh'), `#!/bin/sh
for last; do :; done
printf '%s\\0' "$*" >> '${host}/args'
printf '%s\\0' "$last" >> '${host}/commands'
if [ -e '${host}/refuse' ]; then cat '${host}/refuse' >&2; exit 255; fi
case $last in
	*release.tsv*) cat '${host}/read' ;;
	*app-deploy\\ ssh*) cat '${host}/deploy' ;;
	*admin-release.new*) exit "$(cat '${host}/record-status' 2>/dev/null || echo 0)" ;;
esac
`, { mode: 0o755 })
	writeFileSync(join(bin, 'scp'), `#!/bin/sh
previous=; for last; do archive=$previous; previous=$last; done
cp "$archive" '${host}/sent.oci'
`, { mode: 0o755 })
	vi.stubEnv('PATH', `${bin}:${process.env.PATH}`)
	vi.stubEnv('XDG_CONFIG_HOME', join(root, 'config'))
	vi.stubEnv('XDG_CACHE_HOME', join(root, 'cache'))

	const project = join(root, 'blog')
	mkdirSync(project)
	writeFileSync(join(project, 'package.json'), JSON.stringify({ name: 'blog', kit: { host: 'gp.test' } }))
	vi.spyOn(process, 'cwd').mockReturnValue(project)
	const dir = join(root, 'config', 'ajo', 'hosts', 'gp.test')
	mkdirSync(dir, { recursive: true })
	writeFileSync(join(dir, 'id_ed25519'), 'key', { mode: 0o600 })
	writeFileSync(join(dir, 'host.json'), JSON.stringify({ provider: 'local', release: older, ssh: { address: '127.0.0.1', port: 2222, identity: join(dir, 'id_ed25519') } }), { mode: 0o600 })
	writeFileSync(join(dir, 'known_hosts'), '[127.0.0.1]:2222 ssh-ed25519 AAAA\n', { mode: 0o644 })

	publish(older, 1789000000)
	publish(newer, 1789500000, 1, true)
	state()
})
afterEach(() => {
	vi.restoreAllMocks()
	vi.unstubAllEnvs()
	rmSync(root, { recursive: true, force: true })
})

const updated = () => update(line => reports.push(line), { fetch, signers: allowed })

describe('host update', () => {
	it('sends the newer admin through deploy.sh with --ops, then records its release beside its image ID', async () => {
		expect(await updated()).toEqual({ result: { host: 'gp.test', state: 'updated', from: older, to: newer } })
		expect(readFileSync(join(host, 'sent.oci'), 'utf8')).toBe(`admin of ${newer}`)
		const sent = commands()
		expect(sent[0]).toContain('/usr/local/share/ajo/release.tsv')
		expect(sent[0]).toContain('/var/lib/ajo-ops/deploy/admin-installed')
		expect(sent).toContain(`/usr/local/libexec/ajo/app-deploy ssh '${sent.find(c => c.includes('app-deploy ssh'))!.split("'")[1]}' 'admin' --ops`)
		expect(sent.at(-1)).toContain(`'localhost/admin:v1790000000'`)
		expect(sent.at(-1)).toContain(`'${newer}'`)
		// Every SSH run trusts only a private copy of known_hosts, with no configuration file.
		for (const line of readFileSync(join(host, 'args'), 'utf8').split('\0').slice(0, -1)) {
			expect(line).toMatch(/-F none .*UserKnownHostsFile=\/\S+\/known_hosts/)
			expect(line).not.toContain(join(root, 'config', 'ajo', 'hosts', 'gp.test', 'known_hosts'))
		}
		expect(reports).toContain(`✓ admin ${older} to ${newer}`)
	})

	it('answers admin_is_current when the latest release is the installed one, downloading and sending nothing', async () => {
		state({ release: newer })
		expect(await updated()).toEqual({ result: { host: 'gp.test', state: 'admin_is_current', from: newer, to: newer } })
		expect(commands()).toHaveLength(1)
		expect(fetched.some(url => url.endsWith('admin.oci'))).toBe(false)
	})

	it('never downgrades: the recorded admin of the running image counts, and an older latest release is current', async () => {
		const other = 'hostimage-000000000000000c'
		publish(other, 1789900000)
		state({ recorded: [other, id(1)] })
		expect(await updated()).toMatchObject({ result: { state: 'admin_is_current', from: other, to: other } })
		expect(existsSync(join(host, 'sent.oci'))).toBe(false)
		expect(reports.at(-1)).toContain(`the latest release, ${newer}, is not newer`)

		// A record whose image is not the running admin's no longer names it: the image's own admin counts.
		state({ recorded: [other, id(2)] })
		expect(await updated()).toMatchObject({ result: { state: 'updated', from: older, to: newer } })
	})

	it('never takes an admin neither record names as the image\'s: a newer one deployed by hand is not replaced', async () => {
		const other = 'hostimage-000000000000000c'
		publish(other, 1789900000)
		for (const options of [{ running: id(3) }, { running: id(3), recorded: [other, id(2)] as [string, string] }, { shipped: null }]) {
			rmSync(join(host, 'commands'), { force: true })
			state(options)
			await expect(updated()).rejects.toMatchObject({ code: 'admin_unrecorded', next: expect.stringContaining('/var/lib/ajo-ops/deploy/admin-release') })
			expect(commands()).toHaveLength(1)
		}
		expect(existsSync(join(host, 'sent.oci'))).toBe(false)
		expect(fetched).toEqual([])
	})

	it('refuses an admin that requires another host contract, or a host with no release record, sending nothing', async () => {
		publish(newer, 1789500000, 2, true)
		await expect(updated()).rejects.toMatchObject({ code: 'admin_needs_newer_host', message: expect.stringContaining('requires host contract 2; gp.test provides 1') })
		state({ release: null })
		await expect(updated()).rejects.toMatchObject({ code: 'admin_needs_newer_host', message: expect.stringContaining('no release record') })
		expect(existsSync(join(host, 'sent.oci'))).toBe(false)
		expect(fetched.some(url => url.endsWith('admin.oci'))).toBe(false)
	})

	it('refuses a manifest or an admin archive that does not match the signed checksums before anything is sent', async () => {
		served[`${releases}/download/${newer}/admin.oci`] = 'another admin'
		await expect(updated()).rejects.toMatchObject({ code: 'image_unverified', message: expect.stringContaining('admin.oci') })
		served[`${releases}/download/${newer}/manifest.tsv`] += 'result\tpass\n'
		await expect(updated()).rejects.toMatchObject({ code: 'image_unverified', message: expect.stringContaining('manifest.tsv') })
		expect(commands().some(command => command.includes('app-deploy'))).toBe(false)
	})

	it('reports a failed deployment with its cause and records nothing', async () => {
		state({ deploy: ['app-deploy: failed previous_restored v1790000000'] })
		await expect(updated()).rejects.toMatchObject({ code: 'deploy_failed', message: expect.stringContaining('the previous admin runs again') })
		state({ deploy: ['app-deploy: succeeded ready'] })
		await expect(updated()).rejects.toMatchObject({ code: 'deploy_unconfirmed' })
		expect(commands().some(command => command.includes('admin-release.new'))).toBe(false)
	})

	it('fails when the host cannot record the installed release', async () => {
		writeFileSync(join(host, 'record-status'), '1')
		await expect(updated()).rejects.toMatchObject({ code: 'deploy_failed', message: expect.stringContaining(`record that it runs the admin of ${newer}`) })
	})

	it('refuses a host with no admin container, or that reports its state in another form', async () => {
		state({ running: '' })
		await expect(updated()).rejects.toMatchObject({ code: 'deploy_failed', message: 'gp.test has no admin container' })
		state({ recorded: [newer, 'not an image'] })
		await expect(updated()).rejects.toMatchObject({ code: 'deploy_failed', message: expect.stringContaining('unexpected form') })
		state({ shipped: 'not an image' })
		await expect(updated()).rejects.toMatchObject({ code: 'deploy_failed', message: expect.stringContaining('unexpected form') })
		expect(existsSync(join(host, 'sent.oci'))).toBe(false)
	})

	it('names an untrusted host key and an unreachable host', async () => {
		state({ ssh: 'Host key verification failed.\n' })
		await expect(updated()).rejects.toMatchObject({ code: 'host_key_untrusted' })
		state({ ssh: 'ssh: connect to host 127.0.0.1 port 2222: Connection refused\n' })
		await expect(updated()).rejects.toMatchObject({ code: 'host_unreachable', next: expect.stringContaining('pnpm kit host update') })
		expect(fetched).toEqual([])
	})

	it('needs kit.host, the host directory, its SSH access and its key before any request', async () => {
		const dir = join(root, 'config', 'ajo', 'hosts', 'gp.test')
		rmSync(join(dir, 'known_hosts'))
		await expect(updated()).rejects.toMatchObject({ code: 'host_key_untrusted', next: 'pnpm kit host create --provider local --name gp.test' })
		writeFileSync(join(dir, 'host.json'), '{}', { mode: 0o600 })
		await expect(updated()).rejects.toMatchObject({ code: 'credential_missing' })
		rmSync(dir, { recursive: true })
		await expect(updated()).rejects.toMatchObject({ code: 'host_unknown' })
		writeFileSync(join(process.cwd(), 'package.json'), JSON.stringify({ name: 'blog' }))
		await expect(updated()).rejects.toMatchObject({ code: 'host_unknown', message: 'package.json has no kit.host' })
		expect(commands()).toEqual([])
		expect(fetched).toEqual([])
	})
})
