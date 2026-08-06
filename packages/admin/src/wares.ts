// Root middleware: every request resolves its session, and unsafe cookie-auth
// writes pass CSRF. Both configure() calls are pure assignment — nothing here
// opens the database or the network.

import { readFileSync } from 'node:fs'
import * as auth from 'ajo-kit-auth'
import type { Middleware } from 'ajo-kit'
import { db } from './data'
import { parseHostState } from './host'

auth.configure(() => db())

// Explicit, never derived from a request header: the ceremony compares the
// origin the browser really saw against this list. The default travels the
// one road every other use of the name travels — the host's own projection,
// the same source that names the vhost and the certificate's subject. A
// host with a real name serves its passkeys on that name; without one (dev,
// QEMU's dotless fixture hostname, a missing mount) the tunnel's localhost
// stands, and its credentials stay disposable by design (an rpId is for
// life). Env overrides both, deliberately: a drill may need to disagree
// with the projection. Exported so the Configuration screen reports the
// values actually configured, not a copy that could drift.
export const partyOf = (state: string | undefined, env: { rpId?: string; origins?: string }) => {
	const projected = (() => {
		if (state === undefined) return undefined
		const parsed = parseHostState(state)
		if (parsed.kind !== 'ok') return undefined
		const name = parsed.record.hostname
		// A public name has a dot. A flat one (QEMU's fixture, a bare test
		// host) must not become an rpId the browser will refuse anyway —
		// and empty labels or edge dashes are not a name at all, the same
		// refusals first boot applies to the hostname it renders.
		return name.includes('.') && !name.includes('..') &&
			/^[a-z0-9](?:[a-z0-9.-]*[a-z0-9])?$/.test(name) &&
			!name.split('.').some(label => label.startsWith('-') || label.endsWith('-'))
			? name : undefined
	})()

	return {
		rpId: env.rpId ?? projected ?? 'localhost',
		origins: (env.origins ?? (projected ? `https://${projected}` : 'http://localhost:8080')).split(','),
	}
}

const projection = () => {
	try { return readFileSync(process.env.AJO_STATE_FILE ?? '/ajo/state/host.tsv', 'utf8') }
	catch { return undefined }
}

export const party = partyOf(projection(), {
	rpId: process.env.AJO_RP_ID,
	origins: process.env.AJO_ORIGINS,
})

/** What APP_URL should be for this party, or undefined to leave it alone. */
export const appUrlOf = (relying: { rpId: string }) =>
	relying.rpId === 'localhost' ? undefined : `https://${relying.rpId}`

// The kit's origin(req) refuses to trust a Host header in production —
// correctly: a spoofed Host must not become the trusted origin — and asks
// for APP_URL instead. Nothing injects env through the one launcher, so the
// projection supplies this too, the same one road the rpId and the vhost
// and the certificate's subject already travel. Found live 2026-08-06: the
// first no-tunnel ceremony answered 500 on exactly this line's absence.
// Only when absent, and never for the tunnel's localhost.
const appUrl = appUrlOf(party)
if (!process.env.APP_URL && appUrl) process.env.APP_URL = appUrl

auth.passkey.configure({ ...party, name: 'ajo-server admin' })

export default [auth.wares.session(), auth.wares.csrf] satisfies Middleware[]
