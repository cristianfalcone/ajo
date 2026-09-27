import { createHash } from 'node:crypto'
import { existsSync, readFileSync, mkdtempSync, realpathSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, isAbsolute, join, relative, sep } from 'node:path'
import { fileURLToPath } from 'node:url'
import { spawnSync } from 'node:child_process'
import { appPattern, uploader } from './upload.ts'

// Share OCI construction between SSH transport and App-scoped HTTPS uploads.

export const script = fileURLToPath(new URL('../deploy.sh', import.meta.url))

export interface Step {
	title: string
	cmd: string
	args: string[]
}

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

export interface Context {
	context: string
	file: string
}

// A workspace member's Containerfile builds from the workspace root, so the
// image installs from the same frozen lockfile the repository pins (and
// workspace: dependencies resolve). A standalone App builds from its own
// directory, which is its whole context.
export function buildContext(dir = process.cwd()): Context {
	for (let root = dir; ; ) {
		if (existsSync(join(root, 'pnpm-workspace.yaml'))) return { context: root, file: join(dir, 'Containerfile') }
		const parent = dirname(root)
		if (parent === root) return { context: '.', file: 'Containerfile' }
		root = parent
	}
}

function buildSteps(name: string, archive: string, where: Context): Step[] {
	const image = 'localhost/' + name + ':deploy'
	return [
		{ title: 'build ' + image, cmd: 'podman', args: ['build', '-f', where.file, '-t', image, where.context] },
		{ title: 'save ' + archive, cmd: 'podman', args: ['save', '--format', 'oci-archive', '-o', archive, image] },
	]
}

function execute(step: Step) {
	const result = spawnSync(step.cmd, step.args, { stdio: 'inherit' })
	if (result.error) throw new Error(`${step.cmd}: ${result.error.message}`)
	if (result.status !== 0) throw new Error(`${step.title} failed with status ${result.status}`)
}

/** Builds and deploys through SSH or an App-scoped token; resume observes an existing intent. */
export async function deploy(target: string, opts: DeployOptions, run: (step: Step) => void = execute) {
	if (opts.key && opts.token) throw new Error('--key and --token are mutually exclusive')
	if (opts.resume !== undefined && !opts.token) throw new Error('--resume requires --token')
	if (!opts.key && !opts.token) throw new Error('an identity is required: use --key <file> or --token <file>')
	if (!opts.token && process.platform === 'win32') throw new Error('SSH deployment needs podman, ssh and a POSIX shell: run it from WSL')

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
	const where = buildContext()
	if (remote) {
		let location: string
		try { location = relative(realpathSync(where.context), realpathSync(opts.token!)) }
		catch { throw new Error('Cannot validate the token file against the build context') }
		if (location === '' || (location !== '..' && !location.startsWith('..' + sep) && !isAbsolute(location))) {
			throw new Error('The token file must be outside the Podman build context')
		}
	}
	const workdir = mkdtempSync(join(tmpdir(), 'ajo-deploy-'))
	try {
		const archive = join(workdir, name + '.oci')
		const steps = buildSteps(name, archive, where)
		if (!remote) steps.push({ title: 'deploy ' + unit + ' to ' + target, cmd: 'sh', args: [script, archive, opts.key!, target, unit] })
		for (const step of steps) {
			console.log('\x1b[33m○\x1b[0m ' + step.title)
			run(step)
		}
		if (remote) await remote.send(archive)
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
		.describe('Build this App into an OCI archive and ship it to an ajo-server host')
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
