// Configuration reports only what this process can observe: its own settings
// with where each came from, and whether the host's mounts are actually
// there. What belongs to the host image — the TLS authority, the public
// ports, the image version — is not projected to tenants, and the screen
// says so instead of quoting values it cannot verify. Changing those is
// replacing the host image, never editing a field.

import { existsSync } from 'node:fs'
import { dirname } from 'node:path'
import type { Head, Request } from 'ajo-kit'
import { party } from '../../wares'

/** Where a setting's value came from: deployment env, or the code default. */
export type Setting = { key: string; value: string; source: 'env' | 'default' }
export type Mount = { path: string; present: boolean }

const setting = (key: string, name: string, value: string): Setting => ({
	key,
	value,
	source: process.env[name] === undefined ? 'default' : 'env',
})

export async function head(): Promise<Head> {
	return { title: 'Configuration' }
}

export async function page(req: Request) {
	req.track?.('host')

	const database = process.env.AJO_DB ?? './database.sqlite'
	const state = process.env.AJO_STATE_FILE ?? '/ajo/state/host.tsv'
	const apps = process.env.AJO_APPS_FILE ?? '/ajo/state/apps/apps.tsv'

	return {
		panel: [
			setting('relying party', 'AJO_RP_ID', party.rpId),
			setting('origins', 'AJO_ORIGINS', party.origins.join(', ')),
			setting('port', 'PORT', process.env.PORT ?? '8080'),
			setting('environment', 'NODE_ENV', process.env.NODE_ENV ?? 'development'),
			setting('database', 'AJO_DB', database),
		],
		mounts: [
			{ path: state, present: existsSync(state) },
			{ path: apps, present: existsSync(apps) },
			{ path: dirname(database), present: existsSync(dirname(database)) },
		] satisfies Mount[],
	}
}
