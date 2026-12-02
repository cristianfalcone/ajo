// Shared test harness. The database is in-memory SQLite migrated with the exact
// files the container replays at boot: the auth plugin's compiled migrations
// imported by file path (their package exports only the module surface), then
// the project's through the workspace source. Each test file gets its own
// module registry and therefore its own database. Modules under test are
// imported lazily, so a file sets its environment before they read it.

import { fileURLToPath, pathToFileURL } from 'node:url'
import type { Request, Response } from 'ajo-kit'
import type { Registries } from 'ajo-kit/server'
import { expect, vi } from 'vitest'
import * as invitations from '../db/migrations/0001_invitations'
import * as teams from '../db/migrations/0002_teams'
import * as invites from '../db/migrations/0003_invites'
import * as deploy from '../db/migrations/0004_deploy'
import * as uploads from '../db/migrations/0005_uploads'
import * as deployments from '../db/migrations/0006_deployments'
import * as url from '../db/migrations/0007_deployment_url'
import * as https from '../db/migrations/0008_deployment_https'

const app = fileURLToPath(new URL('../', import.meta.url))

export async function migrate(db: unknown): Promise<void> {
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
	for (const migration of [invitations, teams, invites, deploy, uploads, deployments, url, https]) await migration.up(db as never)
}

/** Connects the kit database in memory, loads the admin wares (the relying
 * party) and applies every migration. */
export async function setup() {
	process.env.DATABASE_PATH = ':memory:'
	const database = await import('ajo-kit/database')
	database.connect(':memory:')
	const { db } = await import('../src/data')
	await import('../src/wares')
	await migrate(db())
	return db
}

/** A response that records the headers written to it. */
export const res = () => ({ setHeader: vi.fn() }) as unknown as Response

/** Runs the session ware, which authenticates a cookie or a bearer token. */
export async function identify(req: Request) {
	const auth = await import('ajo-kit-auth')
	const next = vi.fn()
	await auth.wares.session()(req, res(), next)
	expect(next).toHaveBeenCalledOnce()
	return req
}

/** `req` carrying a fresh browser session cookie for `user`. */
export async function session(user: number, req: Request) {
	const auth = await import('ajo-kit-auth')
	const response = res()
	auth.cookie.write(response, await auth.session.create(user))
	const cookie = String(vi.mocked(response.setHeader).mock.calls[0]![1]).split(';')[0]!
	return identify({ ...req, headers: { ...req.headers, cookie } } as Request)
}

/** The real kit router over `handlers` and `routes` behind the admin's own wares. */
export async function boot(handlers: Registries['handlers'], routes: Registries['routes'] = {}) {
	const { create } = await import('ajo-kit/server')
	return create('', {
		routes,
		handlers,
		wares: {
			'/src/wares.ts': () => import('../src/wares'),
			'/src/(app)/wares.ts': () => import('../src/(app)/wares'),
		},
	})
}
