// Shared test database: in-memory SQLite migrated with the exact files the
// container replays at boot — the auth plugin's compiled migrations imported
// by file path (their package exports only the module surface, but a path is
// a path), and the project migration through the workspace source. Each test
// file gets its own module registry and therefore its own database.

import { fileURLToPath, pathToFileURL } from 'node:url'
import * as invitations from '../db/migrations/0001_invitations'
import * as teams from '../db/migrations/0002_teams'

const app = fileURLToPath(new URL('../', import.meta.url))

export async function migrate(db: unknown): Promise<void> {
	for (const path of [
		'node_modules/ajo-kit-auth/dist/migrations/0001_initial.js',
		'node_modules/ajo-kit-auth/dist/migrations/0002_passkeys.js',
		'node_modules/ajo-kit-auth/dist/migrations/0003_teams.js',
	]) {
		const migration = await import(/* @vite-ignore */ pathToFileURL(`${app}${path}`).href) as {
			up: (db: unknown) => Promise<void>
		}
		await migration.up(db)
	}
	await invitations.up(db as Parameters<typeof invitations.up>[0])
	await teams.up(db as Parameters<typeof teams.up>[0])
}
