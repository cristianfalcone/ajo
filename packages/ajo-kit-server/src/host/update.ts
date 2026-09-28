import type { SpawnSyncReturns } from 'node:child_process'
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { exists, hostOf, owned, sshOf, transfer, unpinned, type Ssh } from '../commands.ts'
import { failure } from '../upload.ts'
import { config } from './ca.ts'
import { remote } from './ready.ts'
import { asset, manifest, tagPattern, type Channel } from './release.ts'

// kit host update: the latest release's admin goes to this project's host,
// over SSH with the operations capability, only when it is newer than the
// installed one and the host provides the contract it requires. It never
// replaces the HostImage.

type Report = (line: string) => void

/** The release whose admin kit host update installed, and that admin's image ID; ajo-ops owns it on the host. */
const record = '/var/lib/ajo-ops/deploy/admin-release'
/** The image ID of the admin the boot installed from the HostImage, when it did; admin-install writes it once. */
const shipped = '/var/lib/ajo-ops/deploy/admin-installed'
const idPattern = /^[0-9a-f]{64}$/

// The image's release record, the running admin's image ID (empty with no
// admin container) and both admin records, as `key<TAB>value` lines.
const read = `set -eu
if [ -e /usr/local/share/ajo/release.tsv ]; then cat /usr/local/share/ajo/release.tsv; fi
status=0
podman container exists admin || status=$?
case $status in
	0) image=$(podman container inspect --format '{{.Image}}' admin); printf 'running\\t%s\\n' "$image" ;;
	1) printf 'running\\t\\n' ;;
	*) exit 1 ;;
esac
if [ -e ${record} ]; then cat ${record}; fi
if [ -e ${shipped} ]; then cat ${shipped}; fi`

/** An SSH failure, by what ssh printed; `action` names what failed on the host itself. */
function failed(run: SpawnSyncReturns<string>, ssh: Ssh, known: string, action: string) {
	const said = (run.stderr ?? '').trim()
	if (/Host key verification failed|REMOTE HOST IDENTIFICATION HAS CHANGED/.test(said)) {
		return failure('host_key_untrusted', `The key of ${ssh.address} is not the one ${known} records`,
			`Stop: confirm the host's key with its operator; kit host update never changes ${known}`)
	}
	if (/Permission denied \(publickey/.test(said)) return failure('credential_rejected', `${ssh.address} refused the SSH identity ${ssh.identity}`, 'Use the host directory kit host create made')
	if (run.status === 255 || run.status === null) {
		return failure('host_unreachable', `SSH to ${ssh.address}:${ssh.port} failed: ${said || run.error?.message || 'no answer'}`,
			`Check that ${ssh.address} answers SSH on port ${ssh.port}, then pnpm kit host update`)
	}
	return failure('deploy_failed', `The host could not ${action}: ${said || `exit status ${run.status}`}`, 'Fix what the host names, then pnpm kit host update')
}

/** What the host says over SSH, trusting only `pinned`: its contract, and the release of the admin it runs. */
function inspect(name: string, ssh: Ssh, known: string, pinned: string) {
	const run = remote(ssh, pinned, read)
	if (run.status !== 0) throw failed(run, ssh, known, 'report its admin')
	const lines = run.stdout.split('\n').slice(0, -1)
	const fields = new Map(lines.map(line => [line.slice(0, line.indexOf('\t')), line.slice(line.indexOf('\t') + 1)]))
	const running = fields.get('running')?.replace(/^sha256:/, '')
	const installed = fields.get('admin_release')
	const image = fields.get('admin_image')?.replace(/^sha256:/, '')
	const boot = fields.get('shipped_image')?.replace(/^sha256:/, '')
	const keys = ['release', 'host_contract', 'running', ...(installed === undefined ? [] : ['admin_release', 'admin_image']), ...(boot === undefined ? [] : ['shipped_image'])]
	if (!fields.has('release')) {
		throw failure('admin_needs_newer_host', `${name} has no release record: its HostImage was built before signed releases`,
			'Replace the host with one kit host create makes; kit host update never replaces the HostImage')
	}
	if (lines.length !== keys.length || keys.some(key => !fields.has(key)) || !tagPattern.test(fields.get('release')!)
		|| !/^[1-9][0-9]{0,8}$/.test(fields.get('host_contract')!) || (running !== '' && !idPattern.test(running!))
		|| (installed !== undefined && (!tagPattern.test(installed) || !idPattern.test(image!))) || (boot !== undefined && !idPattern.test(boot))) {
		throw failure('deploy_failed', `${name} reported its release and admin in an unexpected form`,
			`If ${record} on the host is damaged, remove it, then pnpm kit host update`)
	}
	if (!running) {
		throw failure('deploy_failed', `${name} has no admin container`,
			'Read the host console: its admin install reports why; kit host update replaces an installed admin only')
	}
	// A record names the running admin only while its image is the one recorded. An
	// admin neither record names was deployed by other means, and its release is unknown.
	const release = installed !== undefined && image === running ? installed : boot === running ? fields.get('release')! : undefined
	if (release === undefined) {
		throw failure('admin_unrecorded', `${name} runs an admin (image ${running}) that neither its HostImage nor kit host update installed`,
			`As ajo-ops on the host, write that admin's release to ${record} (lines admin_release<TAB><tag> and admin_image<TAB>${running}), then pnpm kit host update`)
	}
	return { contract: Number(fields.get('host_contract')), release }
}

/**
 * Installs the latest release's admin on the host in `package.json#kit.host`
 * when its signed manifest is newer (a later source commit) than the installed
 * admin's and requires the contract the host provides; returns what the runner prints.
 */
export async function update(report: Report, channel: Omit<Channel, 'report'> = {}) {
	const name = hostOf()
	const dir = join(config(), 'hosts', name)
	if (!exists(dir)) throw failure('host_unknown', `No record of the host ${name} in ${dir}`, 'Run it on the machine whose kit host create made the host')
	const ssh = sshOf(dir)
	if (!ssh) throw failure('credential_missing', `${join(dir, 'host.json')} records no SSH access to ${name}`, 'Run it on the machine whose kit host create made the host')
	const known = join(dir, 'known_hosts')
	if (!exists(known)) throw unpinned(dir)
	const keys = owned(known, 0o022)

	const work = mkdtempSync(join(tmpdir(), 'ajo-update-'))
	try {
		// ssh reads the validated text, not a path that can change meanwhile.
		const pinned = join(work, 'known_hosts')
		writeFileSync(pinned, keys, { mode: 0o600 })
		const host = inspect(name, ssh, known, pinned)
		const from = host.release
		const latest = await manifest(undefined, { report, ...channel })
		const newer = latest.tag !== from && latest.epoch > (await manifest(from, { report, ...channel })).epoch
		if (!newer) {
			report(`✓ admin_is_current: ${name} runs the admin of ${from}${latest.tag === from ? ', the latest release' : `; the latest release, ${latest.tag}, is not newer`}`)
			return { result: { host: name, state: 'admin_is_current', from, to: from } }
		}
		if (latest.contract !== host.contract) {
			throw failure('admin_needs_newer_host', `The admin of ${latest.tag} requires host contract ${latest.contract}; ${name} provides ${host.contract}`,
				`Keep the admin of ${from}, or create a new host from ${latest.tag}: kit host update never replaces the HostImage`)
		}

		report(`○ Download the admin of ${latest.tag}`)
		const file = join(work, 'admin.oci')
		await asset(latest, 'admin.oci', file, channel.fetch)
		report(`○ Send the admin to ${name}`)
		const outcome = await transfer(file, ssh, known, pinned, 'admin', report, true)
		if (outcome.state !== 'succeeded') {
			const cause = `${outcome.detail}${outcome.detail === 'previous_restored' ? ', the previous admin runs again' : ''}`
			throw failure(outcome.state === 'refused' ? 'deploy_refused' : 'deploy_failed', `The admin of ${latest.tag} was ${outcome.state}: ${cause}`,
				'Fix what the host names, then pnpm kit host update')
		}
		// The version names the image the host just loaded, which the record binds.
		if (!/^v[1-9][0-9]{0,11}$/.test(outcome.version ?? '')) {
			throw failure('deploy_unconfirmed', `The host deployed the admin of ${latest.tag} without naming its version`, 'Check the admin on the host')
		}
		const recorded = remote(ssh, pinned, `set -eu
image=$(podman image inspect --format '{{.Id}}' 'localhost/admin:${outcome.version}')
printf 'admin_release\\t%s\\nadmin_image\\t%s\\n' '${latest.tag}' "\${image#sha256:}" > ${record}.new
mv -f ${record}.new ${record}`)
		if (recorded.status !== 0) throw failed(recorded, ssh, known, `record that it runs the admin of ${latest.tag}`)
		report(`✓ admin ${from} to ${latest.tag}`)
		return { result: { host: name, state: 'updated', from, to: latest.tag } }
	} finally {
		rmSync(work, { recursive: true, force: true })
	}
}
