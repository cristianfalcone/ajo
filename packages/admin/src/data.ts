// The database accessor. Production launchers connect and migrate the shared
// handle before bootstrap attaches it here; route modules never open a path of
// their own. Development and focused unit tests may still use the kit's lazy
// default handle when no launcher ran.

import { db as base, type Generated, type Kysely } from 'ajo-kit/database'
import type { Auth } from 'ajo-kit-auth'

/**
 * Single-use invitations. `id` is the sha256 hex of the plaintext token — the
 * plaintext exists only in the one place it was shown. No email column: the
 * bootstrap invitation cannot know it, so the person picks it at claim and it
 * lands directly on the account.
 */
export type Invitations = {
	id: string
	role: string
	name: string
	/** The team the acceptor joins; null attaches the role globally. */
	team: number | null
	expiry: string
	created: Generated<string | null>
	accepted: string | null
	acceptor: number | null
	revoked: string | null
}

export type DB = Auth & { invitations: Invitations }

let attached: Kysely<DB> | undefined

/** Installs the handle connected and migrated by the production launcher. */
export const attach = (database: Kysely<DB>) => { attached = database }

/** The launcher's shared Kysely instance. */
export const db = () => attached ?? base<DB>()
