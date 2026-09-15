// Share the Kysely handle attached by bootstrap; tests may use the kit default.

import { db as base, type Kysely } from 'ajo-kit/database'
import type { Auth } from 'ajo-kit-auth'

/** Durable upload reservations survive credential deletion until files are gone. */
export type Upload = {
	id: string
	user: number
	token: string
	target: string
	size: number
	sha256: string
	offset: number
	state: 'receiving' | 'ready' | 'deleting'
	created: number
	expiry: number
}

/** Immutable deployment identity and its last confirmed host outcome. */
export type Deployment = {
	id: string
	user: number
	token: string
	target: string
	size: number
	sha256: string
	created: number
	/** Host dispatch deadline in Unix seconds. */
	deadline: number
	state: 'submitted' | 'running' | 'succeeded' | 'failed' | 'refused' | 'interrupted'
	detail: string
	version: string
	finished: number
}

export type DB = Auth & { uploads: Upload; deployments: Deployment }

let attached: Kysely<DB> | undefined

/** Installs the handle connected and migrated by the production launcher. */
export const attach = (database: Kysely<DB>) => { attached = database }

/** The launcher's shared Kysely instance. */
export const db = () => attached ?? base<DB>()
