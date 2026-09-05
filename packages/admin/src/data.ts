// Share the Kysely handle attached by bootstrap; tests may use the kit default.

import { db as base, type Kysely } from 'ajo-kit/database'
import type { Auth } from 'ajo-kit-auth'

export type DB = Auth

let attached: Kysely<DB> | undefined

/** Installs the handle connected and migrated by the production launcher. */
export const attach = (database: Kysely<DB>) => { attached = database }

/** The launcher's shared Kysely instance. */
export const db = () => attached ?? base<DB>()
