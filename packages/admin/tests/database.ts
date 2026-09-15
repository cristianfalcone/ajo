// Shared test database: in-memory SQLite migrated with the exact files the
// container replays at boot — the auth plugin's compiled migrations imported
// by file path (their package exports only the module surface, but a path is
// a path), and the project migration through the workspace source. Each test
// file gets its own module registry and therefore its own database.

import { fileURLToPath, pathToFileURL } from 'node:url'
import * as invitations from '../db/migrations/0001_invitations'
import * as teams from '../db/migrations/0002_teams'
import * as invites from '../db/migrations/0003_invites'
import * as deploy from '../db/migrations/0004_deploy'
import * as uploads from '../db/migrations/0005_uploads'
import * as deployments from '../db/migrations/0006_deployments'

const app = fileURLToPath(new URL('../', import.meta.url))

export async function migrate(db: unknown, options: { until?: string } = {}): Promise<void> {
	for (const path of [
		'node_modules/ajo-kit-auth/dist/migrations/0001_initial.js',
		'node_modules/ajo-kit-auth/dist/migrations/0002_passkeys.js',
		'node_modules/ajo-kit-auth/dist/migrations/0003_teams.js',
		'node_modules/ajo-kit-auth/dist/migrations/0004_invites.js',
		'node_modules/ajo-kit-auth/dist/migrations/0005_integrity.js',
		'node_modules/ajo-kit-auth/dist/migrations/0006_subjects.js',
	]) {
		const migration = await import(/* @vite-ignore */ pathToFileURL(`${app}${path}`).href) as {
			up: (db: unknown) => Promise<void>
		}
		await migration.up(db)
	}
	// `until` replays a database as it stood before a later project migration
	// — the shape a migration-move test needs to seed legacy rows into.
	const project = [
		['0001_invitations', invitations],
		['0002_teams', teams],
		['0003_invites', invites],
		['0004_deploy', deploy],
		['0005_uploads', uploads],
		['0006_deployments', deployments],
	] as const
	for (const [name, migration] of project) {
		await migration.up(db as never)
		if (name === options.until) return
	}
}
