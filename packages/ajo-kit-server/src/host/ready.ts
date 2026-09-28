import { spawnSync } from 'node:child_process'
import { accessSync, constants, existsSync, writeFileSync } from 'node:fs'
import { get } from 'node:https'
import type { LookupFunction } from 'node:net'
import { delimiter, join } from 'node:path'
import { setTimeout as sleep } from 'node:timers/promises'
import { failure } from '../upload.ts'

// SSH to a host kit host create made: the identity it holds for the host, the
// host's key pinned only from the list the host serves on its name over
// verified HTTPS, and the admin's claim link read over that SSH.

type Report = (line: string) => void

/** How the host's HTTPS is verified: a local host's root and loopback lookup; none for WebPKI and DNS. */
export interface Tls {
	ca?: string
	lookup?: LookupFunction
}

/** The SSH access to a host: `ajo-ops` at `address` and `port` with the host's `identity`. */
export interface Ssh {
	address: string
	port: number
	identity: string
}

/** Polls a step until it gives a value; the caller bounds it and names what failed. */
export type Until = <T>(step: () => Promise<T | undefined> | T | undefined) => Promise<T>

const object = (value: unknown): value is Record<string, unknown> => value !== null && typeof value === 'object' && !Array.isArray(value)

/** Which of `tools` are not executables on PATH. */
export const missing = (...tools: string[]) => tools.filter(tool => !(process.env.PATH ?? '').split(delimiter).some(folder => {
	try { accessSync(join(folder, tool), constants.X_OK); return folder !== '' } catch { return false }
}))

/** The host's SSH identity, `id_ed25519` in its directory `dir`, made once. */
export function identity(dir: string, name: string) {
	const file = join(dir, 'id_ed25519')
	if (!existsSync(file)) {
		const made = spawnSync('ssh-keygen', ['-q', '-t', 'ed25519', '-N', '', '-C', name, '-f', file], { stdio: 'ignore' })
		if (made.status !== 0) throw failure('internal', `ssh-keygen could not write ${file}`, 'pnpm kit host create again')
	}
	return file
}

/** Verification errors of a certificate the root did not issue for the name; an expired one is left out, as renewal fixes it. */
const foreign = new Set(['UNABLE_TO_VERIFY_LEAF_SIGNATURE', 'UNABLE_TO_GET_ISSUER_CERT', 'UNABLE_TO_GET_ISSUER_CERT_LOCALLY',
	'SELF_SIGNED_CERT_IN_CHAIN', 'DEPTH_ZERO_SELF_SIGNED_CERT', 'CERT_SIGNATURE_FAILURE', 'ERR_TLS_CERT_ALTNAME_INVALID'])

/**
 * GET `https://<name><path>` verified by `tls`; undefined while it does not
 * answer. Under a local root (`ca`), a certificate that root did not issue for
 * the name stops it with `host_unreachable`: only this machine's root signs a
 * local host's certificates, so waiting would not help. Under WebPKI it waits,
 * as DNS may still lead elsewhere.
 */
export function https(name: string, path: string, tls: Tls, accept = '*/*') {
	return new Promise<{ status: number; body: string } | undefined>((done, fail) => {
		const request = get({ host: name, path, ...tls, agent: false, timeout: 5000, headers: { accept } }, response => {
			let body = ''
			response.setEncoding('utf8')
			response.on('data', (chunk: string) => { body += chunk; if (body.length > 65536) response.destroy() })
			response.on('close', () => done(response.complete ? { status: response.statusCode ?? 0, body } : undefined))
		})
		request.on('timeout', () => request.destroy())
		request.on('error', (error: NodeJS.ErrnoException) => {
			if (!tls.ca || !foreign.has(error.code!)) return done(undefined)
			fail(failure('host_unreachable', `https://${name} presents a certificate the local root did not issue for it (${error.code}), as a host made under a replaced root does`,
				`pnpm kit host delete ${name}, then create it again`))
		})
	})
}

/**
 * Pins the SSH key `address:port` presents into `known` when it is the one
 * `listed`, the body of `https://<name>/.well-known/ajo/host-keys` fetched over
 * verified HTTPS; undefined while the port presents no key.
 */
export function pin(name: string, listed: string, ssh: Pick<Ssh, 'address' | 'port'>, known: string) {
	const fingerprint = /^ssh-ed25519 (SHA256:[A-Za-z0-9+/]{43})\n$/.exec(listed)?.[1]
	if (!fingerprint) throw failure('host_key_untrusted', `https://${name}/.well-known/ajo/host-keys does not list one SSH key`, `pnpm kit host delete ${name}, then create it again`)
	// ssh-keyscan names the port only when it is not 22, as known_hosts does.
	const entry = (ssh.port === 22 ? ssh.address : `[${ssh.address}]:${ssh.port}`) + ' ssh-ed25519 '
	const line = spawnSync('ssh-keyscan', ['-p', String(ssh.port), '-t', 'ed25519', ssh.address], { encoding: 'utf8', timeout: 15_000 })
		.stdout?.split('\n').find(scanned => scanned.startsWith(entry))
	if (!line) return undefined
	const listing = spawnSync('ssh-keygen', ['-lf', '-'], { input: line + '\n', encoding: 'utf8' }).stdout ?? ''
	if (listing.split(' ')[1] !== fingerprint) {
		throw failure('host_key_untrusted', `The SSH key on ${ssh.address}:${ssh.port} is not the one https://${name} lists`, `Stop: pnpm kit host delete ${name}, then create it again`)
	}
	writeFileSync(known, line + '\n', { mode: 0o644 })
	return fingerprint
}

/** Runs `command` on the host as `ajo-ops`; only the host's identity and the key in `known` decide trust, with no SSH configuration file. */
export const remote = (ssh: Ssh, known: string, command: string) =>
	spawnSync('ssh', ['-F', 'none', '-i', ssh.identity, '-p', String(ssh.port), '-o', 'BatchMode=yes', '-o', 'IdentitiesOnly=yes',
		'-o', `UserKnownHostsFile=${known}`, '-o', 'GlobalKnownHostsFile=/dev/null', '-o', 'StrictHostKeyChecking=yes', '-o', 'ConnectTimeout=5',
		`ajo-ops@${ssh.address}`, command], { stdio: ['ignore', 'pipe', 'pipe'], encoding: 'utf8', timeout: 30_000 })

/**
 * The admin's claim URL: the last invitation its log holds, read over SSH as
 * `ajo-ops`, while the admin still presents it. Null when the log holds none
 * or the admin no longer presents it (claimed, or expired); undefined while
 * SSH or the admin does not answer.
 */
export async function claim(name: string, ssh: Ssh, known: string, tls: Tls) {
	const read = remote(ssh, known, `podman logs admin 2>&1 | awk -F '\\t' '$1 == "ajo_admin_bootstrap_invite" { path = $2 } END { print path }'`)
	if (read.status !== 0) return undefined
	const path = read.stdout.trim()
	if (!/^\/claim\/[A-Za-z0-9_-]{16,256}$/.test(path)) return null
	// The claim page's route JSON: its loader gives { invite } while the invitation is presentable.
	const answer = await https(name, path, tls, 'application/json')
	if (!answer || answer.status >= 500) return undefined
	let page
	try { page = JSON.parse(answer.body).data.at(-1) } catch {}
	return answer.status === 200 && object(page?.invite) ? `https://${name}${path}` : null
}

/**
 * Waits until the host `name` serves its name over HTTPS verified by `tls`,
 * pins its SSH key into `known` once, waits for the admin and gives its claim link.
 */
export async function ready(name: string, ssh: Ssh, known: string, tls: Tls, until: Until, report: Report) {
	if (!existsSync(known)) {
		report(`○ Waiting for https://${name}`)
		const listed = await until(async () => {
			const answer = await https(name, '/.well-known/ajo/host-keys', tls)
			return answer?.status === 200 ? answer.body : undefined
		})
		report(`○ Pinned the SSH key ${await until(() => pin(name, listed, ssh, known))}`)
	}

	report('○ Waiting for the admin')
	await until(async () => {
		const answer = await https(name, '/', tls)
		return answer && answer.status < 500 ? true : undefined
	})
	// The admin logs its invitation before it listens; its log may trail the first answer by a moment.
	let link: string | null = null
	for (let read = 0; read < 3 && link === null; read++) {
		if (read) await sleep(2000)
		link = await until(() => claim(name, ssh, known, tls))
	}
	return link
}
