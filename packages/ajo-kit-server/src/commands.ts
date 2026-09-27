import { createHash } from 'node:crypto'
import { readFileSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { spawnSync } from 'node:child_process'
import { archive } from './image.ts'
import { appPattern, uploader } from './upload.ts'

// Share the OCI archive between SSH transport and App-scoped HTTPS uploads.

export const script = fileURLToPath(new URL('../deploy.sh', import.meta.url))

export interface DeployOptions {
	key?: string
	token?: string
	resume?: string
	name?: string
}

export function appName(dir = process.cwd()): string {
	const pkg = JSON.parse(readFileSync(join(dir, 'package.json'), 'utf8'))
	if (typeof pkg.name !== 'string' || pkg.name === '') throw new Error('package.json has no name')
	return pkg.name
}

/**
 * The environment is derived from the git branch; the developer never names
 * one. The production branches deploy production; `staging` deploys
 * `staging.<app>`; ANY other branch is a preview whose label is the short
 * hash of the branch NAME — not the commit, so a preview keeps its URL while
 * the branch advances.
 */
export function environmentOf(branch: string): string | undefined {
	if (branch === 'main' || branch === 'master' || branch === 'production') return undefined
	if (branch === 'staging') return 'staging'
	return createHash('sha256').update(branch).digest('hex').slice(0, 6)
}

/** The current branch, or the reason a deploy cannot know its environment. */
export function currentBranch(dir = process.cwd()): string {
	const result = spawnSync('git', ['rev-parse', '--abbrev-ref', 'HEAD'], { cwd: dir, encoding: 'utf8' })
	const branch = result.status === 0 ? (result.stdout ?? '').trim() : ''
	if (!branch) throw new Error('cannot read the git branch: kit deploy derives the environment from it')
	if (branch === 'HEAD') throw new Error('detached HEAD has no branch: previews derive from the branch name')
	return branch
}

/** Packages the sealed App and deploys it through SSH or an App-scoped token; resume observes an existing intent. */
export async function deploy(target: string, opts: DeployOptions) {
	if (opts.key && opts.token) throw new Error('--key and --token are mutually exclusive')
	if (opts.resume !== undefined && !opts.token) throw new Error('--resume requires --token')
	if (!opts.key && !opts.token) throw new Error('an identity is required: use --key <file> or --token <file>')
	if (!opts.token && process.platform === 'win32') throw new Error('SSH deployment needs ssh and a POSIX shell: run it from WSL')

	const name = opts.name || appName()
	if (!appPattern.test(name)) throw new Error('App name must be at most 32 lowercase letters, digits and dashes, starting with a letter and ending with a letter or digit: ' + name)

	if (opts.token && ['admin', 'host'].includes(name)) throw new Error('This App requires an operator deployment with --key')

	const branch = currentBranch()
	const environment = environmentOf(branch)
	const unit = environment ? environment + '.' + name : name
	const remote = opts.token ? uploader(target, opts.token, unit) : undefined
	const label = environment ? (environment === 'staging' ? 'staging' : 'preview ' + environment) : 'production'
	console.log('\x1b[33m○\x1b[0m branch ' + branch + ' → ' + label + ' (' + unit + ')')
	if (opts.resume !== undefined) {
		await remote!.resume(opts.resume)
		console.log('\x1b[32m✓\x1b[0m ' + unit + ' deployment confirmed')
		return
	}
	const workdir = mkdtempSync(join(tmpdir(), 'ajo-deploy-'))
	try {
		const file = join(workdir, name + '.oci')
		console.log('\x1b[33m○\x1b[0m package ' + name)
		writeFileSync(file, archive(), { mode: 0o600 })
		if (remote) await remote.send(file)
		else {
			console.log('\x1b[33m○\x1b[0m deploy ' + unit + ' to ' + target)
			const result = spawnSync('sh', [script, file, opts.key!, target, unit], { stdio: 'inherit' })
			if (result.error) throw new Error('sh: ' + result.error.message)
			if (result.status !== 0) throw new Error('deploy ' + unit + ' to ' + target + ' failed with status ' + result.status)
		}
		console.log('\x1b[32m✓\x1b[0m ' + unit + ' deployed to ' + target)
	} finally {
		rmSync(workdir, { recursive: true, force: true })
	}
}

/**
 * sade passes each option as a string because its default is one (mri keeps the
 * raw text, so numeric-looking IDs and file names stay exact). A repeated flag
 * arrives as an array and a bare flag as '': both are refused.
 */
function text(flag: '--token' | '--resume', value: unknown): string | undefined {
	if (typeof value !== 'string' || (value === '' && process.argv.some(arg => arg === flag || arg.startsWith(flag + '=')))) {
		throw new Error(flag + ' requires one explicit value')
	}
	return value || undefined
}

export function register(cli: any) {
	cli.command('deploy <target>')
		.describe('Package this sealed App as an OCI archive and ship it to an ajo-server host')
		.option('-k, --key', 'SSH identity file for the host')
		.option('--token', 'Plaintext App-scoped bearer token file for an HTTPS admin origin', '')
		.option('--resume', 'Observe this deployment ID with --token; do not build or submit', '')
		.option('-n, --name', 'App name (default: package.json name)')
		.action(async (target: string, opts: DeployOptions) => {
			try {
				await deploy(target, { ...opts, token: text('--token', opts.token), resume: text('--resume', opts.resume) })
			} catch (error) {
				console.error(`\x1b[31m✗\x1b[0m ${error instanceof Error ? error.message : error}`)
				process.exitCode = 1
			}
		})
}
