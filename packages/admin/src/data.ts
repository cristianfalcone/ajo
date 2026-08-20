// The database accessor. Production launchers connect and migrate the shared
// handle before bootstrap attaches it here; route modules never open a path of
// their own. Development and focused unit tests may still use the kit's lazy
// default handle when no launcher ran.

import { db as base, type Kysely } from 'ajo-kit/database'
import type { Auth } from 'ajo-kit-auth'

export type DB = Auth

let attached: Kysely<DB> | undefined

/** Installs the handle connected and migrated by the production launcher. */
export const attach = (database: Kysely<DB>) => { attached = database }

/** The launcher's shared Kysely instance. */
export const db = () => attached ?? base<DB>()
