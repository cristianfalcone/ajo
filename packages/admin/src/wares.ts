// Root middleware: every request resolves its session, and unsafe cookie-auth
// writes pass CSRF. Both configure() calls are pure assignment — nothing here
// opens the database or the network.

import * as auth from 'ajo-kit-auth'
import type { Bootstrap, Middleware } from 'ajo-kit'
import { env, readText } from 'ajo-admin-host'
import { attach, db, type DB } from './data'
import { parseHostState, publicName } from './host'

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
	// The public-name rule lives beside the parser now — the panel's URLs
	// ride the same predicate, so an rpId the browser would refuse and a URL
	// the panel would vouch for can never disagree about what a name is.
	const projected = (() => {
		if (state === undefined) return undefined
		const parsed = parseHostState(state)
		return parsed.kind === 'ok' ? publicName(parsed.record.hostname) : undefined
	})()

	return {
		rpId: env.rpId ?? projected ?? 'localhost',
		origins: (env.origins ?? (projected ? `https://${projected}` : 'http://localhost:8080')).split(','),
	}
}

const projection = () => {
	try { return readText(env.get('AJO_STATE_FILE') ?? '/ajo/state/host.tsv') }
	catch { return undefined }
}

export const party = partyOf(projection(), {
	rpId: env.get('AJO_RP_ID'),
	origins: env.get('AJO_ORIGINS'),
})

/** What APP_URL should be for this party, or undefined to leave it alone. */
export const appUrlOf = (relying: { rpId: string }) =>
	relying.rpId === 'localhost' ? undefined : `https://${relying.rpId}`

// The dev-time host shim derives APP_URL from the projection. The engine
// validates its immutable APP_URL before this module can run, so production
// never reaches this fallback.
const appUrl = appUrlOf(party)
if (!env.get('APP_URL') && appUrl) env.set('APP_URL', appUrl)

auth.passkey.configure({ ...party, name: 'ajo-server admin' })

/** Mints the Owner's one-time way in after migrations and before listening. */
export const bootstrap: Bootstrap<DB> = async ({ db: database }) => {
	attach(database)

	const now = new Date().toISOString()
	const accounts = await database
		.selectFrom('users')
		.select(({ fn }) => fn.countAll().as('total'))
		.executeTakeFirst()

	if (Number(accounts?.total ?? 0) !== 0) return

	const pending = await database
		.selectFrom('invites')
		.select('id')
		.where('accepted', 'is', null)
		.where('revoked', 'is', null)
		.where('expiry', '>=', now)
		.executeTakeFirst()

	if (pending) return

	// 24 hours, the module's original window: the link prints exactly once at
	// boot, and a token that outlives the operator's session is pure exposure.
	const plain = await auth.invite.create({ role: 'owner', ttl: 24 * 60 * 60 * 1000 })
	console.log(`ajo_admin_bootstrap_invite\t/claim/${plain}`)
}

export default [auth.wares.session(), auth.wares.csrf] satisfies Middleware[]
