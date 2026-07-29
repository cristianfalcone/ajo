// The database accessor. Deliberately lazy: importing this module — and with
// it the built server — touches no filesystem. The file opens on the first
// query, and only auth paths query; rendering never does. tests/budget.test.ts
// holds both boundaries: the entry import must survive an unopenable path, and
// the anonymous screen must never be the thing that opens the base.

import { connect, db as base, type Generated } from 'ajo-kit/database'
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
	expiry: string
	created: Generated<string | null>
	accepted: string | null
	acceptor: number | null
	revoked: string | null
}

export type DB = Auth & { invitations: Invitations }

let opened = false

/** The shared Kysely instance, opening SQLite on first use. */
export const db = () => {
	if (!opened) {
		connect(process.env.AJO_DB ?? './database.sqlite')
		opened = true
	}
	return base<DB>()
}
