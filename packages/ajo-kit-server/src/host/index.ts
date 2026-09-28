import { existsSync, lstatSync, readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { failure } from '../upload.ts'
import { config } from './ca.ts'
import * as local from './local.ts'

// kit host create and kit host delete. A host's state is one directory,
// ~/.config/ajo/hosts/<host>/, which kit deploy reads for its credential.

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
export async function create(options: { provider?: string; name?: string }, report: Report) {
	const { provider, name = '' } = options
	if (provider !== 'local') {
		throw failure('provider_unknown', provider === undefined ? 'kit host create needs --provider' : `Unknown provider: ${provider}`,
			`pnpm kit host create --provider local --name ${hostPattern.test(name) ? name : 'notes.localhost'}`)
	}
	if (!hostPattern.test(name) || !name.endsWith('.localhost')) {
		throw failure('name_invalid', `A local host's --name is a full host name ending in .localhost: ${JSON.stringify(name)}`,
			'pnpm kit host create --provider local --name notes.localhost')
	}
	const host = await local.create(name, report)
	report(`✓ ${name} is ready: ${host.admin}`)
	report(host.claim ? `  Claim the admin (single use, 24 hours): ${host.claim}`
		: `  No claim link: the admin is claimed, or its link expired (if no owner can sign in: pnpm kit host delete ${name}, then create it again)`)
	report(`  Trust the local root once in each browser: import ${host.root} as a certificate authority for websites`)
	report('  (Chrome: chrome://certificate-manager; Firefox: about:preferences#privacy, View Certificates, Authorities)')
	const project = point(name, report)
	const first = host.claim ? 'Trust the root, open the claim link' : 'Trust the root, sign in to the admin'
	return {
		result: { host: name, provider, ...host, project },
		next: project ? `${first}, then pnpm kit deploy` : `${first}, then set "kit": { "host": "${name}" } in an App's package.json and pnpm kit deploy`,
	}
}

/** Stops and removes a host that kit host create made; the name is the confirmation. */
export async function remove(host: string, report: Report) {
	const dir = join(config(), 'hosts', host)
	let stat
	try { stat = hostPattern.test(host) ? lstatSync(dir) : undefined } catch {}
	if (!stat?.isDirectory()) throw failure('host_unknown', `No host ${JSON.stringify(host)} in ${join(config(), 'hosts')}`, 'Name a host kit host create made')
	if (!local.record(dir)) throw failure('host_unknown', `${host} was not made by kit host create`, `Remove ${dir} if you no longer need it`)
	await local.remove(dir)
	report(`✓ Deleted ${host}`)
	return { result: { host, deleted: true } }
}

export function register(cli: any) {
	cli.command('host create', {
		describe: 'Create a host for Apps, or resume it; writes package.json#kit.host when run in a project',
		options: {
			provider: { type: 'string', describe: 'Where the host runs: local' },
			name: { type: 'string', describe: 'The full host name, such as notes.localhost' },
		},
		action: ({ options, report }: { options: { provider?: string; name?: string }; report: Report }) => create(options, report),
	})
	cli.command('host delete <host>', {
		describe: 'Power off a host kit host create made and remove its directory',
		action: ({ args: [host], report }: { args: string[]; report: Report }) => remove(host, report),
	})
}
