// The mail channel. Server-only twice over: ajo-kit-mail declares itself
// serverOnly, and the only importer of this module is handler.ts. The panel
// sees a label and outcomes — never the configuration, never the key.
//
// The configuration is the host's first managed secret. It lives in the data
// leaf — /ajo/data survives every deploy and is deliberately NOT part of the
// exported backup — and it is read fresh on every send, so rotating the key
// or fixing an address needs no restart. No file means no channel: in
// production nothing is sent and the panel says so; in development the
// capture transport stands in so the whole machinery runs.

import { writeAtomic } from 'ajo-admin-host'
import { configure, deliver } from 'ajo-kit-mail'
import { capture } from 'ajo-kit-mail/capture'
import { http } from 'ajo-kit-mail/http'
import { env } from 'ajo-kit/platform'
import { DATA, read } from './files'
import { join } from './path'

const FILE = join(DATA, 'mail.json')

/** The one provider wired so far. The shape leaves room for a second. */
export type MailConfig = {
	provider: 'resend'
	key: string
	from: string
	to: string
}

/** What the panel may see of the channel: label and addresses, never the key. */
export type Mail = { label: string; from?: string; to?: string }

// The Configuration action validates what it writes and ajo-kit-mail's seal()
// is the delivery boundary; a file missing a field or naming another provider
// reads as "unconfigured" in the panel instead of failing the first incident.
const filled = (value: unknown): value is string => typeof value === 'string' && value !== ''

/** Parses the channel configuration, failing closed to undefined. */
export const parseMailConfig = (raw: string): MailConfig | undefined => {
	try {
		const value = JSON.parse(raw) as Partial<Record<keyof MailConfig, unknown>> | null
		if (value?.provider !== 'resend' || !filled(value.key) || !filled(value.from) || !filled(value.to)) return undefined
		return { provider: 'resend', key: value.key, from: value.from, to: value.to }
	} catch {
		return undefined
	}
}

const resend = (config: MailConfig) => http({
	url: 'https://api.resend.com/emails',
	// A factory, so a rotated key in the file is read per send, never
	// captured at boot.
	headers: () => ({ Authorization: `Bearer ${config.key}` }),
	body: mail => ({
		from: mail.from.name ? `${mail.from.name} <${mail.from.address}>` : mail.from.address,
		to: [mail.to.address],
		subject: mail.subject,
		text: mail.text,
	}),
	id: payload => (payload as { id?: string } | undefined)?.id,
	label: 'resend',
})

let seen: string | symbol | undefined
let active: Mail = { label: 'unconfigured' }

const NOTHING = Symbol('no file')

/** The channel as the panel may show it: reads the configuration and
 * (re)installs the transport when it changed. The key never leaves this
 * module: not masked, not last-four, not at all. */
export const view = (): Mail => {
	const raw = read(FILE) ?? NOTHING

	if (raw === seen) return active
	seen = raw

	const config = typeof raw === 'string' ? parseMailConfig(raw) : undefined
	if (config) {
		configure({ transport: resend(config), from: config.from })
		active = { label: config.provider, from: config.from, to: config.to }
	} else if (env('NODE_ENV') !== 'production') {
		configure({ transport: capture({ log: true }), from: { address: 'alerts@ajo.test', name: 'Ajo Alerts' } })
		active = { label: 'capture (dev)', from: 'alerts@ajo.test', to: 'owner@ajo.test' }
	} else {
		// No file, or a file that does not parse: nothing is sent, and the
		// panel wears the label. A wrong key still configures; that failure
		// belongs to delivery, where it comes back classified per send.
		active = { label: 'unconfigured' }
	}
	return active
}

/**
 * Writes the channel configuration: the panel's hand, behind the
 * config:manage ability, whose action validates the addresses. A blank key
 * means "keep the one already configured", so rotating an address never asks
 * the Owner to retype the secret. The write is staged-then-renamed, and the
 * next send re-arms from the file.
 */
export const install = (input: { key?: string; from: string; to: string }): { ok: true } | { ok: false; reason: string } => {
	let key = input.key
	if (!key) {
		const raw = read(FILE)
		key = raw === undefined ? undefined : parseMailConfig(raw)?.key
	}
	if (!key) return { ok: false, reason: 'a key is required the first time' }
	try {
		writeAtomic(FILE, `${JSON.stringify({ provider: 'resend', key, from: input.from, to: input.to }, null, '\t')}\n`)
	} catch {
		return { ok: false, reason: 'cannot write the channel file' }
	}
	seen = undefined
	return { ok: true }
}

/** Sends one alert mail. Never throws; the outcome is the caller's to record. */
export const post = async (subject: string, body: string): Promise<{ ok: boolean; code?: string }> => {
	const current = view()
	if (!current.to) return { ok: false, code: 'unconfigured' }
	const outcome = await deliver({ to: current.to, subject, text: body, kind: 'alert' })
	return outcome.ok ? { ok: true } : { ok: false, code: outcome.code }
}
