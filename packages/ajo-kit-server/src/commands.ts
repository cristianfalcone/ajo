import { createHash } from 'node:crypto'
import { closeSync, constants, fstatSync, lstatSync, mkdtempSync, openSync, readFileSync, realpathSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { basename, dirname, isAbsolute, join, resolve, sep } from 'node:path'
import { fileURLToPath } from 'node:url'
import { spawn, spawnSync } from 'node:child_process'
import { createInterface } from 'node:readline'
import { hostPattern, register as registerHost } from './host/index.ts'
import { config, lookup } from './host/ca.ts'
import { archive } from './image.ts'
import { appPattern, Failure, failure, local, uploader, type Receipt } from './upload.ts'

// kit deploy: build and seal through kit, write the OCI archive, send it with
// the credential recorded for the App's host and wait for the host's outcome.

export const script = fileURLToPath(new URL('../deploy.sh', import.meta.url))

type Report = (line: string) => void

/** A host's SSH access as `host.json#ssh` records it; its key is in the host's `known_hosts`. */
export interface Ssh {
	address: string
	port: number
	identity: string
}

/** What a deployment reports: a token receipt, or the host's lines over SSH. */
interface Outcome {
	state?: Receipt['state']
	detail?: string
	version?: string
	url?: string
	https?: string
	missing?: string
	id?: string
}

const message = (error: unknown) => error instanceof Error ? error.message : String(error)

const addressPattern = /^[a-z0-9](?:[a-z0-9.-]{0,251}[a-z0-9])?$/

/** The host of the project in `dir`: `package.json#kit.host`. */
export function hostOf(dir = process.cwd()) {
	const host = JSON.parse(readFileSync(join(dir, 'package.json'), 'utf8')).kit?.host
	if (typeof host !== 'string' || !hostPattern.test(host)) {
		throw failure('host_unknown', host === undefined ? 'package.json has no kit.host' : `package.json#kit.host is not a host name: ${JSON.stringify(host)}`,
			'Add "kit": { "host": "apps.example.com" } to package.json, with the name of your host')
	}
	return host
}

/** The App and host this project deploys: `package.json#name` without its npm scope, and `package.json#kit.host`. */
export function project(dir = process.cwd()) {
	const pkg = JSON.parse(readFileSync(join(dir, 'package.json'), 'utf8'))
	const app = typeof pkg.name === 'string' ? pkg.name.replace(/^@[^/]+\//, '') : ''
	if (!appPattern.test(app)) {
		throw failure('name_invalid', `package.json#name ${JSON.stringify(pkg.name)} is not an App name`,
			'Rename package.json#name to at most 32 lowercase letters, digits and dashes, starting with a letter and ending with a letter or digit')
	}
	return { app, host: hostOf(dir) }
}

/**
 * The environment is derived from the git branch; the developer never names
 * one. The production branches deploy production; `staging` deploys
 * `staging.<app>`; ANY other branch is a preview whose label is the short
 * hash of the branch NAME (not the commit), so a preview keeps its URL while
 * the branch advances.
 */
export function environmentOf(branch: string): string | undefined {
	if (branch === 'main' || branch === 'master' || branch === 'production') return undefined
	if (branch === 'staging') return 'staging'
	return createHash('sha256').update(branch).digest('hex').slice(0, 6)
}

/** The current branch, also before the first commit. */
export function currentBranch(dir = process.cwd()): string {
	const result = spawnSync('git', ['symbolic-ref', '-q', '--short', 'HEAD'], { cwd: dir, encoding: 'utf8' })
	const branch = (result.stdout ?? '').trim()
	if (result.status === 0 && branch) return branch
	if (result.status === 1) throw failure('branch_unknown', 'HEAD is detached: kit deploy derives the environment from the branch name', 'git switch <branch>')
	throw failure('branch_unknown', 'kit deploy derives the environment from the Git branch, and this is not a Git repository', 'git init -b main')
}

export const exists = (path: string) => {
	try { lstatSync(path); return true } catch (error) {
		if ((error as NodeJS.ErrnoException).code === 'ENOENT') return false
		throw error
	}
}

/** The text of a regular file of this user whose mode has none of `mask`'s bits. */
export function owned(path: string, mask: number) {
	let fd: number | undefined
	try {
		fd = openSync(path, constants.O_RDONLY | constants.O_NOFOLLOW)
		const stat = fstatSync(fd)
		if (stat.isFile() && stat.uid === process.getuid!() && (stat.mode & mask) === 0 && stat.size <= 65536) return readFileSync(fd, 'utf8')
	} catch {} finally { if (fd !== undefined) closeSync(fd) }
	throw failure('credential_missing', `${path} must be a regular file of yours that others cannot ${mask === 0o077 ? 'read' : 'write'}`,
		`chmod ${mask === 0o077 ? 600 : 644} ${path}`)
}

/** The SSH access the host's `host.json` records, if any. */
export function sshOf(directory: string): Ssh | undefined {
	const file = join(directory, 'host.json')
	if (!exists(file)) return undefined
	const text = owned(file, 0o077)
	let record
	try { record = JSON.parse(text) } catch {}
	const ssh = record?.ssh
	if (record && typeof record === 'object' && !Array.isArray(record) && ssh === undefined) return undefined
	if (ssh && typeof ssh === 'object' && Object.keys(ssh).sort().join() === 'address,identity,port'
		&& typeof ssh.address === 'string' && addressPattern.test(ssh.address)
		&& Number.isInteger(ssh.port) && ssh.port > 0 && ssh.port < 65536
		&& typeof ssh.identity === 'string' && isAbsolute(ssh.identity) && !ssh.identity.includes('\0')) return ssh
	throw failure('host_unknown', `${file} is not a valid host record`, `Record the host's SSH access in ${file} again, or remove it`)
}

/**
 * The failure for SSH access in `directory` that records no host key. For a
 * host kit host create made, the next step is that command, which pins the key
 * only after the host lists it over verified HTTPS.
 */
export function unpinned(directory: string) {
	const known = join(directory, 'known_hosts')
	let provider
	try { provider = JSON.parse(owned(join(directory, 'host.json'), 0o077)).provider } catch {}
	return failure('host_key_untrusted', `No host key is recorded in ${known}`, provider === 'local' || provider === 'digitalocean'
		? `pnpm kit host create --provider ${provider} --name ${basename(directory)}` : `Record the host's verified SSH key in ${known}`)
}

/** Refuses a credential the App image could package. */
function outside(file: string) {
	let real: string
	try { real = realpathSync(file) } catch {
		throw failure('credential_missing', `The credential ${file} does not exist`, `Save it as ${file}`)
	}
	let sealed = resolve('dist', 'ajo')
	try { sealed = realpathSync(sealed) } catch {}
	if (real === sealed || real.startsWith(sealed + sep)) {
		throw failure('credential_missing', `The credential ${file} is inside dist/ajo, which the App image packages`, `Move ${file} out of dist/ajo`)
	}
}

/**
 * Runs `kit build --json` with the kit that runs this command; resolves once
 * dist/ajo is sealed. The build's own lines (its tools' warnings included) are
 * shown, as details, only when it does not seal.
 */
async function seal(report: Report) {
	const child = spawn(process.execPath, [...process.execArgv, process.argv[1], 'build', '--json'], { stdio: ['ignore', 'pipe', 'pipe'] })
	let output = ''
	let log = ''
	child.stdout.setEncoding('utf8').on('data', (text: string) => { output += text })
	child.stderr.setEncoding('utf8').on('data', (text: string) => { log += text })
	const status = await new Promise<number | null>((done, fail) => { child.once('error', fail); child.once('close', done) })
	let document
	try { document = JSON.parse(output) } catch {}
	if (!document?.result?.sealed) {
		// A result's error and next step are this command's own ✗ and next: lines.
		for (const line of log.split('\n')) if (line && !(document && /^(✗|next:) /.test(line))) report('  ' + line)
	}
	if (!document) throw failure('build_failed', `kit build exited with status ${status} and no result`, 'Fix the error above, then pnpm kit deploy')
	if (!document.ok) throw failure(document.error.code, document.error.message, document.next)
	if (!document.result.sealed) throw failure('seal_failed', 'kit build did not seal the App: ajo-engine-compiler is not installed', document.next)
}

/**
 * Sends the archive with deploy.sh, trusting only `pinned`, the private copy of
 * the host key file `known` validated before the build, and reads the host's
 * outcome lines. deploy.sh's own lines are ○ lines and a preview's link is one;
 * any other line (SSH's, the host's cause and log tail) is a detail shown only
 * when the deployment does not succeed. `ops`, for the admin that kit host
 * update sends, grants the host-operations capability.
 */
export async function transfer(file: string, ssh: Ssh, known: string, pinned: string, unit: string, report: Report, ops = false): Promise<Outcome> {
	const child = spawn('sh', [script, file, ssh.identity, 'ajo-ops@' + ssh.address, unit, ...(ops ? ['--ops'] : []), '--known-hosts', pinned, '--port', String(ssh.port)],
		{ stdio: ['ignore', 'pipe', 'pipe'] })
	const outcome: Outcome = {}
	const details: string[] = []
	let error = ''
	let submitted = false
	let untrusted = false
	let denied = false
	createInterface({ input: child.stdout }).on('line', line => {
		const [, key = '', rest = ''] = /^app-deploy: (\S+) ?(.*)$/.exec(line) ?? []
		if (line.startsWith('[ajo] ')) {
			submitted ||= line === '[ajo] deploying ' + unit
			report('○ ' + line.slice(6))
		} else if (key === 'url' || key === 'https' || key === 'missing') outcome[key] = rest
		else if (['succeeded', 'failed', 'refused', 'interrupted'].includes(key)) {
			const [detail, version] = rest.split(' ')
			Object.assign(outcome, { state: key, detail, version })
		} else if (line.startsWith('preview-link: ')) report('○ Preview link: ' + line.slice(14))
		else details.push(line)
	})
	createInterface({ input: child.stderr }).on('line', line => {
		if (line.startsWith('[ajo] [error] ')) { error = line.slice(14); return }
		untrusted ||= /Host key verification failed|REMOTE HOST IDENTIFICATION HAS CHANGED/.test(line)
		// Only ssh's own authentication failure: the host's helpers share this stream.
		denied ||= /Permission denied \(publickey/.test(line)
		if (line.startsWith('[ajo] ')) report('○ ' + line.slice(6))
		else details.push(line)
	})
	const status = await new Promise<number | null>((done, fail) => { child.once('error', fail); child.once('close', done) })
	if (outcome.state !== 'succeeded') for (const line of details) report('  ' + line)
	if (outcome.state) return outcome
	if (untrusted) {
		throw failure('host_key_untrusted', `The key of ${ssh.address} is not the one ${known} records`,
			`Stop: confirm the host's key with its operator; kit deploy never changes ${known}`)
	}
	if (denied) throw failure('credential_rejected', `${ssh.address} refused the SSH identity ${ssh.identity}`, `Record the host's operator identity in ${join(dirname(known), 'host.json')}`)
	if (submitted) throw failure('deploy_unconfirmed', error || `The SSH deployment of ${unit} ended with status ${status} and no result`, `Check ${unit} on the host before deploying again`)
	throw failure('host_unreachable', error || `deploy.sh exited with status ${status}`,
		`Check that ${ssh.address} answers SSH on port ${ssh.port}, then pnpm kit ${ops ? 'host update' : 'deploy'}`)
}

/** The command's result for a success, or the failure the host's outcome names. */
function settle(outcome: Outcome, app: string, unit: string, environment: string | undefined, host: string, report: Report) {
	const { state, detail, version, url, https, id } = outcome
	if (state === 'succeeded' && url) {
		const pending = https?.startsWith('pending ')
		report(`✓ ${app} is live: ${url}${pending ? ` (HTTPS ${https})` : ''}`)
		const kind = environment === undefined ? 'production' : environment === 'staging' ? 'staging' : 'preview'
		return {
			result: { app, unit, environment: kind, url, https: https || null, version, id: id ?? null },
			next: pending ? `The host requests the certificate again by itself: every minute while it has no certificate for its own name, else every 15 minutes, and less often (up to once a day) after failed attempts; until then ${url} answers over HTTP`
				: kind === 'preview' ? 'Previews are private: the host operator gives out the access link' : undefined,
		}
	}
	if (state === 'refused' && detail === 'env_missing') {
		const names = outcome.missing?.split(' ').join(', ')
		throw failure('env_missing', `The host has no ${names || 'value for a name the App requires'} for ${unit}`,
			`Set ${names ? 'them' : 'the names the App requires'} at https://${host}/apps/${app}/settings/secrets, then pnpm kit deploy`)
	}
	const recovery = id ? `; deployment ${id}` : ''
	if (state === 'succeeded') throw failure('deploy_unconfirmed', `The host deployed ${unit} without reporting its URL${recovery}`, `Check ${unit} on the host`)
	if (state === 'refused') throw failure('deploy_refused', `The host refused ${unit}: ${detail}${recovery}`, 'Fix what the host names, then pnpm kit deploy')
	throw failure('deploy_failed', `Deployment ${state} for ${unit}: ${detail}${detail === 'previous_restored' ? ', the previous version runs again' : ''}${recovery}`,
		'Fix the cause above, then pnpm kit deploy')
}

/**
 * The certificate of this machine's local root, never its key: a local host
 * (`<name>.localhost`) is reachable only from the machine that made it, and
 * only that root verifies it.
 */
function trust(host: string) {
	const file = join(config(), 'ca', 'root.pem')
	try { return owned(file, 0o022) } catch {
		throw failure('credential_missing', `${file}, the local root that verifies https://${host}, is missing or not a file of yours that others cannot write`,
			`pnpm kit host create --provider local --name ${host}`)
	}
}

/** A token transport failure with the next step for this host and token file. */
function explain(error: unknown, host: string, token: string) {
	if (!(error instanceof Failure)) return error
	const tokens = `https://${host}/account/tokens`
	const next = error.next ?? {
		credential_missing: `Create an App token at ${tokens} and save it as the only line of ${token}, mode 600`,
		credential_rejected: `The token in ${token} cannot deploy this App: create one with apps:deploy at ${tokens}`,
		host_unreachable: `Check that https://${host} answers, then pnpm kit deploy`,
	}[error.code] ?? 'Fix what the host names, then pnpm kit deploy'
	return failure(error.code, error.message, next)
}

/**
 * Builds, seals, packages and deploys this App to its host with the credential
 * in `~/.config/ajo/hosts/<host>/`: the SSH access `host.json` records, else the
 * App token `tokens/<app>`, sent only to `https://<host>`, which a local host's
 * root verifies. `resume` observes an existing token deployment instead.
 */
export async function deploy(resume: string | undefined, report: Report) {
	const { app, host } = project()
	const branch = currentBranch()
	const environment = environmentOf(branch)
	const unit = environment ? environment + '.' + app : app
	const directory = join(config(), 'hosts', host)
	const token = join(directory, 'tokens', app)
	const save = `Create an App token at https://${host}/account/tokens and save it as ${token}, mode 600`
	if (!exists(directory)) throw failure('host_unknown', `No record of the host ${host} in ${directory}`, save)
	const ssh = resume === undefined ? sshOf(directory) : undefined
	if (!ssh && !exists(token)) throw failure('credential_missing', `No SSH access or App token for ${app} on ${host}`, save)
	if (!ssh && ['admin', 'host'].includes(app)) throw failure('name_invalid', `${app} deploys only with the host's SSH access`, 'Rename package.json#name')
	outside(ssh ? ssh.identity : token)
	const known = join(directory, 'known_hosts')
	let keys = ''
	if (ssh) {
		if (!exists(known)) throw unpinned(directory)
		keys = owned(known, 0o022)
	}

	const label = environment ? (environment === 'staging' ? 'staging' : 'preview ' + environment) : 'production'
	report(`○ Branch ${branch}: ${label} (${unit})`)
	let remote
	try {
		remote = ssh ? undefined : uploader('https://' + host, token, unit,
			{ report, ...host.endsWith('.localhost') && { fetch: local(trust(host), lookup) } })
	} catch (error) { throw explain(error, host, token) }
	if (resume !== undefined) {
		try { return settle(await remote!.resume(resume) as Outcome, app, unit, environment, host, report) }
		catch (error) { throw explain(error, host, token) }
	}
	if (process.platform !== 'linux' || process.arch !== 'x64') {
		throw failure('platform_unsupported', 'Sealing an App needs Linux x64, where ajo-engine-compiler runs', 'Deploy from Linux x64, such as a CI runner')
	}

	report('○ Build and seal')
	await seal(report)
	const workdir = mkdtempSync(join(tmpdir(), 'ajo-deploy-'))
	try {
		const file = join(workdir, app + '.oci')
		report('○ Package ' + app)
		try { writeFileSync(file, archive(), { mode: 0o600 }) }
		catch (error) { throw failure('build_failed', message(error), 'Fix the error above, then pnpm kit deploy') }
		report('○ Send to ' + host)
		if (ssh) {
			// ssh reads the validated text, not a path that can change during the build.
			const pinned = join(workdir, 'known_hosts')
			writeFileSync(pinned, keys, { mode: 0o600 })
			return settle(await transfer(file, ssh, known, pinned, unit, report), app, unit, environment, host, report)
		}
		try { return settle(await remote!.send(file) as Outcome, app, unit, environment, host, report) }
		catch (error) { throw explain(error, host, token) }
	} finally {
		rmSync(workdir, { recursive: true, force: true })
	}
}

export function register(cli: any) {
	cli.command('deploy', {
		describe: 'Build, seal and deploy this App to the host in package.json#kit.host',
		options: {
			resume: { type: 'string', describe: 'Observe this token deployment ID; build and send nothing' },
		},
		action: ({ options, report }: { options: { resume?: string }; report: Report }) => deploy(options.resume, report),
	})
	registerHost(cli)
}
