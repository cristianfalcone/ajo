import { existsSync, lstatSync, readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { failure } from '../upload.ts'
import { config, owned } from './ca.ts'
import * as digitalocean from './digitalocean.ts'
import * as local from './local.ts'
import { update } from './update.ts'

// kit host create, update and delete, for a local host or a DigitalOcean one.
// A host's state is one directory, ~/.config/ajo/hosts/<host>/, which kit
// deploy reads for its credential.

type Report = (line: string) => void

/** A full host name: lowercase DNS labels, at least two. */
export const hostPattern = /^(?=.{1,253}$)[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)+$/

/** Sets `package.json#kit.host` in the current directory, keeping the file's indentation. */
function point(host: string, report: Report) {
	const file = join(process.cwd(), 'package.json')
	if (!existsSync(file)) return false
	const text = readFileSync(file, 'utf8')
	const pkg = JSON.parse(text)
	if (pkg.kit?.host === host) return true
	pkg.kit = { ...pkg.kit, host }
	writeFileSync(file, JSON.stringify(pkg, null, /^[ \t]+/m.exec(text)?.[0] ?? '\t') + (text.endsWith('\n') ? '\n' : ''))
	report(`○ package.json#kit.host is ${host}`)
	return true
}

/** Creates the host `name` with `provider`, or resumes it; returns what the runner prints. */
export async function create(options: { provider?: string; name?: string; region?: string; size?: string }, report: Report) {
	const { provider, name = '', region, size } = options
	if (provider !== 'local' && provider !== 'digitalocean') {
		throw failure('provider_unknown', provider === undefined ? 'kit host create needs --provider: local or digitalocean' : `Unknown provider: ${provider} (local or digitalocean)`,
			`pnpm kit host create --provider local --name ${hostPattern.test(name) ? name : 'notes.localhost'}`)
	}
	if (provider === 'local') {
		if (region !== undefined) throw failure('usage', '--region applies to DigitalOcean only', `pnpm kit host create --provider local --name ${hostPattern.test(name) ? name : 'notes.localhost'}`)
		if (size !== undefined) throw failure('usage', '--size applies to DigitalOcean only', `pnpm kit host create --provider local --name ${hostPattern.test(name) ? name : 'notes.localhost'}`)
		if (!hostPattern.test(name) || !name.endsWith('.localhost')) {
			throw failure('name_invalid', `A local host's --name is a full host name ending in .localhost: ${JSON.stringify(name)}`,
				'pnpm kit host create --provider local --name notes.localhost')
		}
		const host = await local.create(name, report)
		report(`✓ ${name} is ready: ${host.admin}`)
		claimed(name, host.claim, report)
		report(`  Trust the local root once in each browser: import ${host.root} as a certificate authority for websites`)
		report('  (Chrome: chrome://certificate-manager; Firefox: about:preferences#privacy, View Certificates, Authorities)')
		const project = point(name, report)
		const first = host.claim ? 'Trust the root, open the claim link' : 'Trust the root, sign in to the admin'
		return {
			result: { host: name, provider, state: 'ready', ...host, project },
			next: project ? `${first}, then pnpm kit deploy` : `${first}, then set "kit": { "host": "${name}" } in an App's package.json and pnpm kit deploy`,
		}
	}
	// A public name: DNS labels whose last one is not all digits, and no .localhost.
	if (!hostPattern.test(name) || name.endsWith('.localhost') || /^[0-9]+$/.test(name.slice(name.lastIndexOf('.') + 1))) {
		throw failure('name_invalid', `A DigitalOcean host's --name is a full public host name you can point DNS at: ${JSON.stringify(name)}`,
			'pnpm kit host create --provider digitalocean --name apps.example.com')
	}
	if (region !== undefined && !digitalocean.regionPattern.test(region)) {
		throw failure('usage', `--region is a DigitalOcean region slug such as ${digitalocean.region}: ${JSON.stringify(region)}`, `pnpm kit host create --provider digitalocean --name ${name}`)
	}
	if (size !== undefined && !digitalocean.sizePattern.test(size)) {
		throw failure('usage', `--size is a DigitalOcean size slug such as ${digitalocean.size}: ${JSON.stringify(size)}`, `pnpm kit host create --provider digitalocean --name ${name}`)
	}
	const host = await digitalocean.create(name, region, report, size)
	if (host.state === 'waiting_dns') {
		return {
			result: { host: name, provider, ...host, project: point(name, report) },
			next: `Create the two A records at your DNS provider, then pnpm kit host create --provider digitalocean --name ${name} again`,
		}
	}
	report(`✓ ${name} is ready: ${host.admin}`)
	claimed(name, host.claim, report)
	const project = point(name, report)
	const first = host.claim ? 'Open the claim link' : 'Sign in to the admin'
	return {
		result: { host: name, provider, ...host, project },
		next: project ? `${first}, then pnpm kit deploy` : `${first}, then set "kit": { "host": "${name}" } in an App's package.json and pnpm kit deploy`,
	}
}

/** Prints the admin's claim link, or why there is none. */
function claimed(name: string, claim: string | null, report: Report) {
	report(claim ? `  Claim the admin (single use, 24 hours): ${claim}`
		: `  No claim link: the admin is claimed, or its link expired (if no owner can sign in: pnpm kit host delete ${name}, then create it again)`)
}

/** Removes a host that kit host create made, and what it made at its provider; the name is the confirmation. */
export async function remove(host: string, report: Report) {
	const dir = join(config(), 'hosts', host)
	let stat
	try { stat = hostPattern.test(host) ? lstatSync(dir) : undefined } catch {}
	if (!stat?.isDirectory()) throw failure('host_unknown', `No host ${JSON.stringify(host)} in ${join(config(), 'hosts')}`, 'Name a host kit host create made')
	// The provider picks the reader, which validates the whole record.
	let provider
	try { provider = JSON.parse(owned(join(dir, 'host.json'), true)).provider } catch {}
	const ocean = provider === 'digitalocean' ? digitalocean.record(dir) : undefined
	if (ocean) await digitalocean.remove(dir, ocean, report)
	else if (provider === 'local' && local.record(dir)) await local.remove(dir)
	else throw failure('host_unknown', `${host} was not made by kit host create`, `Remove ${dir} if you no longer need it`)
	report(`✓ Deleted ${host}`)
	return { result: { host, deleted: true } }
}

export function register(cli: any) {
	cli.command('host create', {
		describe: 'Create a host for Apps, or resume it; writes package.json#kit.host when run in a project',
		options: {
			provider: { type: 'string', describe: 'Where the host runs: local or digitalocean' },
			name: { type: 'string', describe: 'The full host name, such as notes.localhost or apps.example.com' },
			region: { type: 'string', describe: `The DigitalOcean region slug (default ${digitalocean.region})` },
			size: { type: 'string', describe: `The DigitalOcean Droplet size slug (default ${digitalocean.size})` },
		},
		action: ({ options, report }: { options: { provider?: string; name?: string; region?: string; size?: string }; report: Report }) => create(options, report),
	})
	cli.command('host update', {
		describe: 'Install the latest release\'s admin on the host in package.json#kit.host, when it is newer and the host provides its contract',
		action: ({ report }: { report: Report }) => update(report),
	})
	cli.command('host delete <host>', {
		describe: 'Delete a host kit host create made, with what it made at its provider, and remove its directory',
		action: ({ args: [host], report }: { args: string[]; report: Report }) => remove(host, report),
	})
}
