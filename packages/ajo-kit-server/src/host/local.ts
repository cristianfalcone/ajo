import { spawnSync } from 'node:child_process'
import { accessSync, constants, existsSync, mkdirSync, readdirSync, readFileSync, realpathSync, rmSync, writeFileSync } from 'node:fs'
import { get } from 'node:https'
import { createServer, Socket } from 'node:net'
import { delimiter, dirname, extname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { failure } from '../upload.ts'
import { directory } from './acme.ts'
import { config, lookup, owned, root } from './ca.ts'
import { image, type Channel } from './release.ts'

// A local host: the HostImage in QEMU with KVM on this machine, reached on
// loopback ports 80, 443 and a free SSH port. QEMU runs this module for each
// guest connection to the metadata address (hostname, public-keys and the
// user-data that names the local ACME responder), as a provider would serve it.

type Report = (line: string) => void

/** What `host.json` records for a local host. */
export interface Local {
	provider: 'local'
	/** The release tag whose image the host's disk overlays. */
	release: string
	ssh: { address: '127.0.0.1'; port: number; identity: string }
}

const self = fileURLToPath(import.meta.url)
const acme = join(dirname(self), 'acme' + extname(self))
const hosts = () => join(config(), 'hosts')
const sleep = (ms: number) => new Promise(done => setTimeout(done, ms))
const object = (value: unknown): value is Record<string, unknown> => value !== null && typeof value === 'object' && !Array.isArray(value)
const exactly = (value: unknown, ...keys: string[]): value is Record<string, unknown> =>
	object(value) && Object.keys(value).sort().join() === keys.sort().join()

/**
 * The local host recorded in `dir`, undefined when `dir` has no `host.json`.
 * Anything but a local record kit host create wrote is refused.
 */
export function record(dir: string): Local | undefined {
	const file = join(dir, 'host.json')
	let value
	try { value = JSON.parse(owned(file, true)) } catch (error) {
		if ((error as NodeJS.ErrnoException).code === 'ENOENT') return undefined
	}
	const ssh = value?.ssh
	if (exactly(value, 'provider', 'release', 'ssh') && value.provider === 'local'
		&& typeof value.release === 'string' && /^[a-z0-9][a-z0-9.-]{0,127}$/.test(value.release)
		&& exactly(ssh, 'address', 'identity', 'port') && ssh.address === '127.0.0.1' && ssh.identity === join(dir, 'id_ed25519')
		&& Number.isInteger(ssh.port) && (ssh.port as number) > 1023 && (ssh.port as number) < 65536) return value as unknown as Local
	throw failure('host_unknown', `${file} is not a local host record of kit host create, or not a private file of yours`,
		`Remove ${dir} if you no longer need it`)
}

/** The QEMU process of the host in `dir`, when it runs: the pid its file names, running on this disk. */
function pid(dir: string) {
	try {
		const id = Number(readFileSync(join(dir, 'qemu.pid'), 'utf8'))
		return Number.isInteger(id) && id > 0 && readFileSync(`/proc/${id}/cmdline`, 'utf8').split('\0').some(arg => arg.includes(join(dir, 'disk.qcow2'))) ? id : undefined
	} catch { return undefined }
}

const onPath = (tool: string) => (process.env.PATH ?? '').split(delimiter).some(folder => {
	try { accessSync(join(folder, tool), constants.X_OK); return folder !== '' } catch { return false }
})

/** Linux x86_64, QEMU, bzip2, the OpenSSH client and a usable /dev/kvm. */
function prerequisites() {
	if (process.platform !== 'linux' || process.arch !== 'x64') {
		throw failure('local_unsupported', 'A local host runs on Linux x86_64 with KVM only', 'Create the local host on Linux x86_64 with KVM')
	}
	const qemu = ['qemu-system-x86_64', 'qemu-img', 'bzip2'].filter(tool => !onPath(tool))
	if (qemu.length) {
		throw failure('qemu_missing', `A local host needs ${qemu.join(', ')} on PATH`,
			'Install QEMU and bzip2 from your distribution (on Debian and Ubuntu: sudo apt install qemu-system-x86 qemu-utils bzip2), then pnpm kit host create again')
	}
	const ssh = ['ssh', 'ssh-keygen', 'ssh-keyscan'].filter(tool => !onPath(tool))
	if (ssh.length) {
		throw failure('local_unsupported', `A local host needs the OpenSSH client: ${ssh.join(', ')} is not on PATH`,
			'Install the OpenSSH client (on Debian and Ubuntu: sudo apt install openssh-client), then pnpm kit host create again')
	}
	try { accessSync('/dev/kvm', constants.R_OK | constants.W_OK) } catch {
		throw failure('local_unsupported', 'A local host needs KVM: /dev/kvm is missing or you cannot read and write it',
			'Enable KVM and give your user read and write access to /dev/kvm, usually through the kvm group')
	}
}

/** Resolves with the error code of listening on 127.0.0.1:`port`, or the port listened on (a free one for 0). */
function listen(port: number) {
	return new Promise<string | number>(done => {
		const server = createServer()
		server.once('error', (error: NodeJS.ErrnoException) => done(error.code ?? 'error'))
		server.listen(port, '127.0.0.1', () => {
			const { port } = server.address() as { port: number }
			server.close(() => done(port))
		})
	})
}

/** Ports 80 and 443 of loopback must be free and bindable without root. */
async function ports() {
	for (const port of [80, 443]) {
		const result = await listen(port)
		if (result === 'EACCES') {
			throw failure('privileged_ports', `Binding 127.0.0.1:${port} needs root on this machine`,
				"Once, as root: echo 'net.ipv4.ip_unprivileged_port_start=80' | sudo tee /etc/sysctl.d/ajo.conf && sudo sysctl -p /etc/sysctl.d/ajo.conf (any local user can then bind ports 80 to 1023)")
		}
		if (typeof result === 'string') {
			throw failure('privileged_ports', `127.0.0.1:${port} is not free (${result})`, `Stop the program that listens on 127.0.0.1:${port}, then pnpm kit host create again`)
		}
	}
}

/** One argument for QEMU's guestfwd command: a GLib shell word, with commas doubled for the option parser. */
const word = (text: string) => `'${text.replaceAll("'", `'\\''`)}'`.replaceAll(',', ',,')

/** Boots the host in `dir` from a copy-on-write overlay of `base`, detached from this process. */
function boot(dir: string, name: string, host: Local, base: string) {
	const disk = join(dir, 'disk.qcow2')
	if (!existsSync(disk)) {
		const created = spawnSync('qemu-img', ['create', '-q', '-f', 'qcow2', '-F', 'raw', '-b', base, disk, '20G'], { encoding: 'utf8' })
		if (created.status !== 0) throw failure('host_unreachable', `qemu-img could not create ${disk}: ${(created.stderr ?? '').trim()}`, 'Fix the error above, then pnpm kit host create again')
	}
	const node = (...args: string[]) => [process.execPath, '--no-warnings', ...args].map(word).join(' ')
	const network = [
		'user,id=n0,restrict=on,ipv6=off,net=169.254.0.0/16,host=169.254.0.2,dhcpstart=169.254.0.20',
		`guestfwd=tcp:169.254.169.254:80-cmd:${node(self, 'metadata', name)}`,
		`guestfwd=tcp:169.254.169.254:443-cmd:${node(acme, name)}`,
		`hostfwd=tcp:127.0.0.1:${host.ssh.port}-169.254.0.20:22`,
		'hostfwd=tcp:127.0.0.1:80-169.254.0.20:80',
		'hostfwd=tcp:127.0.0.1:443-169.254.0.20:443',
	].join(',')
	const started = spawnSync('qemu-system-x86_64', ['-machine', 'q35,accel=kvm', '-cpu', 'host', '-m', '1024',
		'-nodefaults', '-no-user-config', '-display', 'none', '-serial', `file:${join(dir, 'serial.log')}`,
		'-drive', `file=${disk},format=qcow2,if=virtio`, '-netdev', network, '-device', 'virtio-net-pci,netdev=n0',
		'-daemonize', '-pidfile', join(dir, 'qemu.pid')], { stdio: ['ignore', 'ignore', 'pipe'], encoding: 'utf8', timeout: 60_000 })
	if (started.status !== 0) {
		throw failure('host_unreachable', `QEMU did not start: ${(started.stderr || started.error?.message || '').trim()}`, 'Fix the error above, then pnpm kit host create again')
	}
}

/** GET `https://<name><path>` through loopback, trusting only the local root; undefined while it does not answer. */
function https(name: string, path: string, ca: string, accept = '*/*') {
	return new Promise<{ status: number; body: string } | undefined>(done => {
		const request = get({ host: name, path, ca, lookup, agent: false, timeout: 5000, headers: { accept } }, response => {
			let body = ''
			response.setEncoding('utf8')
			response.on('data', (chunk: string) => { body += chunk; if (body.length > 65536) response.destroy() })
			response.on('close', () => done(response.complete ? { status: response.statusCode ?? 0, body } : undefined))
		})
		request.on('timeout', () => request.destroy())
		request.on('error', () => done(undefined))
	})
}

/** Removes a local host: stops its QEMU and deletes its directory. */
export async function remove(dir: string) {
	const id = pid(dir)
	if (id) {
		process.kill(id, 'SIGKILL')
		for (let i = 0; i < 50 && pid(dir); i++) await sleep(100)
		if (pid(dir)) throw failure('internal', `QEMU ${id} did not stop`, `kill ${id}, then pnpm kit host delete again`)
	}
	rmSync(dir, { recursive: true, force: true })
}

/**
 * Pins the SSH key the host's port presents into `known` when it is the one
 * `listed`, the body of `https://<name>/.well-known/ajo/host-keys` fetched over
 * HTTPS verified by the local root; undefined while the port presents no key.
 */
export function pin(name: string, listed: string, port: number, known: string) {
	const fingerprint = /^ssh-ed25519 (SHA256:[A-Za-z0-9+/]{43})\n$/.exec(listed)?.[1]
	if (!fingerprint) throw failure('host_key_untrusted', `https://${name}/.well-known/ajo/host-keys does not list one SSH key`, `pnpm kit host delete ${name}, then create it again`)
	const line = spawnSync('ssh-keyscan', ['-p', String(port), '-t', 'ed25519', '127.0.0.1'], { encoding: 'utf8', timeout: 15_000 })
		.stdout?.split('\n').find(entry => entry.startsWith(`[127.0.0.1]:${port} ssh-ed25519 `))
	if (!line) return undefined
	const listing = spawnSync('ssh-keygen', ['-lf', '-'], { input: line + '\n', encoding: 'utf8' }).stdout ?? ''
	if (listing.split(' ')[1] !== fingerprint) {
		throw failure('host_key_untrusted', `The SSH key on 127.0.0.1:${port} is not the one https://${name} lists`, `Stop: pnpm kit host delete ${name}, then create it again`)
	}
	writeFileSync(known, line + '\n', { mode: 0o644 })
	return fingerprint
}

/**
 * The admin's claim URL: the last invitation its log holds, read over SSH as
 * `ajo-ops`, while the admin still presents it. Null when the log holds none
 * or the admin no longer presents it (claimed, or expired); undefined while
 * SSH or the admin does not answer.
 */
export async function claim(name: string, ssh: Local['ssh'], known: string, ca: string) {
	// No SSH configuration file: only the host's identity and pinned key decide trust.
	const read = spawnSync('ssh', ['-F', 'none', '-i', ssh.identity, '-p', String(ssh.port), '-o', 'BatchMode=yes', '-o', 'IdentitiesOnly=yes',
		'-o', `UserKnownHostsFile=${known}`, '-o', 'GlobalKnownHostsFile=/dev/null', '-o', 'StrictHostKeyChecking=yes', '-o', 'ConnectTimeout=5',
		'ajo-ops@127.0.0.1', `podman logs admin 2>&1 | awk -F '\\t' '$1 == "ajo_admin_bootstrap_invite" { path = $2 } END { print path }'`],
	{ stdio: ['ignore', 'pipe', 'ignore'], encoding: 'utf8', timeout: 30_000 })
	if (read.status !== 0) return undefined
	const path = read.stdout.trim()
	if (!/^\/claim\/[A-Za-z0-9_-]{16,256}$/.test(path)) return null
	// The claim page's route JSON: its loader gives { invite } while the invitation is presentable.
	const answer = await https(name, path, ca, 'application/json')
	if (!answer || answer.status >= 500) return undefined
	let page
	try { page = JSON.parse(answer.body).data.at(-1) } catch {}
	return answer.status === 200 && object(page?.invite) ? `https://${name}${path}` : null
}

/**
 * Creates or resumes the local host `name` (ending in `.localhost`): checks
 * this machine, fetches and verifies the latest HostImage, boots it with the
 * local CA's user-data, pins its SSH key from the list it serves over HTTPS
 * and reads the admin's claim link over SSH.
 */
export async function create(name: string, report: Report, channel: Omit<Channel, 'report'> = {}) {
	prerequisites()
	const dir = join(hosts(), name)
	let host = record(dir)
	if (!host) {
		let others: string[] = []
		try { others = readdirSync(hosts()) } catch {}
		const other = others.find(entry => {
			if (entry === name) return false
			try { return record(join(hosts(), entry)) !== undefined } catch { return false }
		})
		if (other) throw failure('local_host_exists', `This machine already has the local host ${other}; its ports 80 and 443 hold one`, `pnpm kit host delete ${other}`)
	}
	const running = host !== undefined && pid(dir) !== undefined
	if (!running) await ports()
	const ca = root(join(config(), 'ca'))
	if (!running) {
		const release = await image(host?.release, { report, ...channel })
		if (!host) {
			const port = await listen(0)
			mkdirSync(dir, { recursive: true, mode: 0o700 })
			const identity = join(dir, 'id_ed25519')
			if (!existsSync(identity)) {
				const made = spawnSync('ssh-keygen', ['-q', '-t', 'ed25519', '-N', '', '-C', name, '-f', identity], { stdio: 'ignore' })
				if (made.status !== 0) throw failure('internal', `ssh-keygen could not write ${identity}`, 'pnpm kit host create again')
			}
			host = { provider: 'local', release: release.tag, ssh: { address: '127.0.0.1', port: port as number, identity } }
			writeFileSync(join(dir, 'host.json'), JSON.stringify(host, null, '\t') + '\n', { mode: 0o600 })
		}
		report(`○ Boot ${name} from ${release.tag}`)
		boot(dir, name, host, release.file)
	}

	const deadline = Date.now() + 10 * 60_000
	/** Polls `step` until it gives a value, while the host runs and neither first boot nor the admin install failed. */
	async function until<T>(step: () => Promise<T | undefined> | T | undefined): Promise<T> {
		for (;;) {
			const value = await step()
			if (value !== undefined) return value
			let serial = ''
			try { serial = readFileSync(join(dir, 'serial.log'), 'latin1') } catch {}
			if (!pid(dir) || /\[ajo\] result=degraded|\[ajo\] \[error\] admin-install: /.test(serial)) {
				throw failure('host_unreachable', `The local host ${name} ${pid(dir) ? 'failed its first boot or its admin install' : 'stopped'}`, `Read ${join(dir, 'serial.log')}, then pnpm kit host delete ${name}`)
			}
			if (Date.now() > deadline) {
				throw failure('host_timeout', `${name} did not answer over HTTPS within 10 minutes`, `Read ${join(dir, 'serial.log')}, or pnpm kit host create again to keep waiting`)
			}
			await sleep(2000)
		}
	}

	const known = join(dir, 'known_hosts')
	if (!existsSync(known)) {
		report(`○ Waiting for https://${name}`)
		const listed = await until(async () => {
			const answer = await https(name, '/.well-known/ajo/host-keys', ca.pem)
			return answer?.status === 200 ? answer.body : undefined
		})
		report(`○ Pinned the SSH key ${await until(() => pin(name, listed, host!.ssh.port, known))}`)
	}

	report('○ Waiting for the admin')
	await until(async () => {
		const answer = await https(name, '/', ca.pem)
		return answer && answer.status < 500 ? true : undefined
	})
	// The admin logs its invitation before it listens; its log may trail the first answer by a moment.
	let link: string | null = null
	for (let read = 0; read < 3 && link === null; read++) {
		if (read) await sleep(2000)
		link = await until(() => claim(name, host!.ssh, known, ca.pem))
	}
	return { release: host!.release, admin: `https://${name}`, claim: link, root: join(config(), 'ca', 'root.pem') }
}

/** Answers one metadata request on descriptor 0, the guest's connection. */
function metadata(name: string) {
	const dir = join(hosts(), name)
	const socket = new Socket({ fd: 0, readable: true, writable: true })
	let head = ''
	socket.setEncoding('latin1')
	socket.on('data', (chunk: string) => {
		head += chunk
		if (!head.includes('\n') && head.length < 8192) return
		socket.removeAllListeners('data')
		const [method, path] = head.split('\n')[0].split(' ')
		const leaves: Record<string, () => string> = {
			'/metadata/v1/hostname': () => name,
			'/metadata/v1/public-keys': () => owned(join(dir, 'id_ed25519.pub'), false),
			'/metadata/v1/user-data': () => `acme_directory ${directory}\n` + owned(join(config(), 'ca', 'root.pem'), false),
		}
		const body = method === 'GET' && Object.hasOwn(leaves, path) ? leaves[path]() : undefined
		const text = body ?? 'not found\n'
		socket.end(`HTTP/1.0 ${body === undefined ? '404 Not Found' : '200 OK'}\r\nContent-Type: text/plain\r\nContent-Length: ${Buffer.byteLength(text)}\r\nConnection: close\r\n\r\n${text}`)
	})
}

// `node --no-warnings local.js metadata <host>`: QEMU's guestfwd command for the
// metadata address, one process per connection with the socket on descriptors 0 to 2.
if (process.argv[1] && realpathSync(process.argv[1]) === self && process.argv[2] === 'metadata') {
	setTimeout(() => process.exit(1), 10_000).unref()
	const name = process.argv[3] ?? ''
	if (/^[a-z0-9.-]{1,253}\.localhost$/.test(name)) metadata(name)
	else process.exit(1)
}
