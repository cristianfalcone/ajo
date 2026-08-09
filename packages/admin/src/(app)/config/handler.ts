// Configuration reports only what this process can observe: its own settings
// with where each came from, and whether the host's mounts are actually
// there. What belongs to the host image — the TLS authority, the public
// ports, the image version — is not projected to tenants, and the screen
// says so instead of quoting values it cannot verify. Changing those is
// replacing the host image, never editing a field.

import { env, stat } from 'ajo-admin-host'
import type { ActionContext, Head, Request, Response } from 'ajo-kit'
import { Failure } from 'ajo-kit'
import { maxLength, object, optional, parse, pipe, string, trim } from 'ajo-kit/validate'
import * as mailer from '../../mailer'
import { databaseFile, dirname } from '../../path'
import { party } from '../../wares'

/** Where a setting's value came from: deployment env, or the code default. */
export type Setting = { key: string; value: string; source: 'env' | 'default' }
export type Mount = { path: string; present: boolean }
/** The mail channel as the screen may see it: label and addresses, no key. */
export type Mail = { label: string; from?: string; to?: string }

const Channel = object({
	key: optional(pipe(string(), trim(), maxLength(1024)), ''),
	from: pipe(string(), trim(), maxLength(254)),
	to: pipe(string(), trim(), maxLength(254)),
})

const setting = (key: string, name: string, value: string): Setting => ({
	key,
	value,
	source: env.get(name) === undefined ? 'default' : 'env',
})

const present = (path: string) => {
	try { stat(path); return true }
	catch { return false }
}

export async function head(): Promise<Head> {
	return { title: 'Configuration' }
}

export async function page(req: Request) {
	req.track?.('host')

	const database = env.get('DATABASE_PATH') ?? './database.sqlite'
	const state = env.get('AJO_STATE_FILE') ?? '/ajo/state/host.tsv'
	const apps = env.get('AJO_APPS_FILE') ?? '/ajo/state/apps/apps.tsv'
	const databaseDirectory = dirname(databaseFile(database))

	return {
		panel: [
			setting('relying party', 'AJO_RP_ID', party.rpId),
			setting('origins', 'AJO_ORIGINS', party.origins.join(', ')),
			setting('port', 'PORT', env.get('PORT') ?? '8080'),
			setting('environment', 'NODE_ENV', env.get('NODE_ENV') ?? 'development'),
			setting('database', 'DATABASE_PATH', database),
		],
		mounts: [
			{ path: state, present: present(state) },
			{ path: apps, present: present(apps) },
			{ path: databaseDirectory, present: present(databaseDirectory) },
		] satisfies Mount[],
		mail: mailer.view() satisfies Mail,
	}
}

export const actions = {

	// The channel's whole write path: validated shape in, mailer.install's
	// verdict out. A blank key keeps the configured one, so rotating an
	// address never asks the Owner to retype the secret; the response is
	// the new view — label and addresses, never the key.
	channel: async (req: Request, _res: Response, context: ActionContext) => {
		const input = parse(Channel, req.body)
		const outcome = mailer.install(input)
		if (!outcome.ok) throw new Failure(400, outcome.reason)
		context.emit('host')
		return { mail: mailer.view() }
	},

	// One real send through the configured transport, so "it is set up"
	// never has to be taken on faith: the mail either lands in the inbox or
	// this returns the classified failure.
	probe: async () => {
		const outcome = await mailer.post(
			'[ajo] test: the mail channel works',
			'Sent from the Configuration screen. If you are reading this, alerts can reach you.',
		)
		return outcome
	},
}
