import { createHash } from 'node:crypto'
import { existsSync, readFileSync, mkdtempSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { spawnSync } from 'node:child_process'

// The host-side half is deploy.sh, shipped with this package. It owns the
// careful parts of the contract -- loopback-only publish, refusing to replace
// a running App, never accepting an unknown host key, success only when the
// App answers -- and test/deploy.test.sh holds it to them. This module only
// builds the OCI archive and hands it over.

export const script = fileURLToPath(new URL('../deploy.sh', import.meta.url))

export interface Step {
	title: string
	cmd: string
	args: string[]
}

export interface DeployOptions {
	key?: string
	name?: string
}

export function appName(dir = process.cwd()): string {
	const pkg = JSON.parse(readFileSync(join(dir, 'package.json'), 'utf8'))
	if (typeof pkg.name !== 'string' || pkg.name === '') throw new Error('package.json has no name')
	return pkg.name
}

/**
 * The environment, derived from the git branch — the developer never names
 * one (D24/D25). The production branches deploy production; `staging`
 * deploys `staging.<app>`; ANY other branch is a preview whose label is the
 * short hash of the branch NAME — not the commit, so a preview keeps its
 * URL while the branch advances.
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

export function plan(target: string, name: string, key: string, archive: string, where: Context = buildContext(), environment?: string): Step[] {
	const image = `localhost/${name}:deploy`
	const unit = environment ? `${environment}.${name}` : name
	return [
		{ title: `build ${image}`, cmd: 'podman', args: ['build', '-f', where.file, '-t', image, where.context] },
		{ title: `save ${archive}`, cmd: 'podman', args: ['save', '--format', 'oci-archive', '-o', archive, image] },
		{ title: `deploy ${unit} to ${target}`, cmd: 'sh', args: [script, archive, key, target, name, ...(environment ? ['--env', environment] : [])] },
	]
}

function execute(step: Step) {
	const result = spawnSync(step.cmd, step.args, { stdio: 'inherit' })
	if (result.error) throw new Error(`${step.cmd}: ${result.error.message}`)
	if (result.status !== 0) throw new Error(`${step.title} failed with status ${result.status}`)
}

export async function deploy(target: string, opts: DeployOptions, run: (step: Step) => void = execute) {

	if (process.platform === 'win32') throw new Error('kit deploy needs podman, ssh and a POSIX shell: run it from WSL')

	const key = opts.key
	if (!key) throw new Error('an SSH identity is required: kit deploy <user@host> --key <file>')

	const name = opts.name || appName()
	if (!/^[a-z][a-z0-9-]*$/.test(name)) throw new Error(`App name must be lowercase alphanumeric with dashes: ${name}`)

	// The branch decides where this lands, and the derivation is said OUT
	// LOUD before anything builds: a deploy that silently went to production
	// because someone forgot which branch they were on is the accident this
	// line exists to prevent.
	const branch = currentBranch()
	const environment = environmentOf(branch)
	const unit = environment ? `${environment}.${name}` : name
	console.log(`\x1b[33m○\x1b[0m branch ${branch} → ${environment ? (environment === 'staging' ? 'staging' : `preview ${environment}`) : 'production'} (${unit})`)

	const workdir = mkdtempSync(join(tmpdir(), 'ajo-deploy-'))

	try {
		for (const step of plan(target, name, key, join(workdir, `${name}.oci`), buildContext(), environment)) {
			console.log(`\x1b[33m○\x1b[0m ${step.title}`)
			run(step)
		}
		console.log(`\x1b[32m✓\x1b[0m ${unit} deployed to ${target}`)
	} finally {
		rmSync(workdir, { recursive: true, force: true })
	}
}

export function register(cli: any) {
	cli.command('deploy <target>')
		.describe('Build this App into an OCI archive and ship it to an ajo-server host')
		.option('-k, --key', 'SSH identity file for the host')
		.option('-n, --name', 'App name (default: package.json name)')
		.action(async (target: string, opts: DeployOptions) => {
			try {
				await deploy(target, opts)
			} catch (error) {
				console.error(`\x1b[31m✗\x1b[0m ${error instanceof Error ? error.message : error}`)
				process.exitCode = 1
			}
		})
}
