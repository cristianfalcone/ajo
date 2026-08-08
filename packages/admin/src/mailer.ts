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

import { readFileSync } from 'node:fs'
import { configure, deliver } from 'ajo-kit-mail'
import { capture } from 'ajo-kit-mail/capture'
import { http } from 'ajo-kit-mail/http'

const FILE = process.env.AJO_MAIL_FILE ?? '/ajo/data/mail.json'

/** The one provider wired so far. The shape leaves room for a second. */
export type MailConfig = {
	provider: 'resend'
	key: string
	from: string
	to: string
}

// The full validation boundary is ajo-kit-mail's seal(); this only refuses
// shapes that could never configure, so a typo reads as "unconfigured" in
// the panel instead of as a refusal on the first incident.
// Written with escapes on purpose, like every control-byte regex in this
// repository: a literal control byte is invisible in a diff.
const CONTROL = /[\u0000-\u001f\u007f]/
const text = (value: unknown): value is string =>
	typeof value === 'string' && value.length > 0 && value.length <= 1024 &&
	!CONTROL.test(value)

// Bare addresses only — `alerts@ajo.dev`, never `Ajo <alerts@ajo.dev>`:
// seal() treats a string sender as a bare address, so a display name here
// would fail every send. Light on purpose; seal() is the real boundary.
const address = (value: unknown): value is string =>
	text(value) && /^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(value)

/** Parses the channel configuration, failing closed to undefined. */
export const parseMailConfig = (raw: string): MailConfig | undefined => {
	try {
		const value = JSON.parse(raw) as Record<string, unknown>
		if (!value || typeof value !== 'object') return undefined
		if (value.provider !== 'resend') return undefined
		if (!text(value.key) || !address(value.from) || !address(value.to)) return undefined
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

type Channel = { label: string; to?: string }

let seen: string | symbol | undefined
let active: Channel = { label: 'unconfigured' }

const NOTHING = Symbol('no file')

/** Reads the configuration and (re)installs the transport when it changed. */
const arm = (): Channel => {
	let raw: string | symbol
	try { raw = readFileSync(FILE, 'utf8') }
	catch { raw = NOTHING }

	if (raw === seen) return active
	seen = raw

	const config = typeof raw === 'string' ? parseMailConfig(raw) : undefined
	if (config) {
		configure({ transport: resend(config), from: config.from })
		active = { label: config.provider, to: config.to }
	} else if (process.env.NODE_ENV !== 'production') {
		configure({ transport: capture({ log: true }), from: { address: 'alerts@ajo.test', name: 'Ajo Alerts' } })
		active = { label: 'capture (dev)', to: 'owner@ajo.test' }
	} else {
		// No file, or a file that does not parse: nothing is sent, and the
		// panel wears the label. A wrong key still configures — that failure
		// belongs to delivery, where it comes back classified per send.
		active = { label: 'unconfigured' }
	}
	return active
}

/** The label the panel shows for the channel. */
export const channel = () => arm().label

/** Sends one alert mail. Never throws; the outcome is the caller's to record. */
export const post = async (subject: string, body: string): Promise<{ ok: boolean; code?: string }> => {
	const current = arm()
	if (!current.to) return { ok: false, code: 'unconfigured' }
	const outcome = await deliver({ to: current.to, subject, text: body, kind: 'alert' })
	return outcome.ok ? { ok: true } : { ok: false, code: outcome.code }
}
