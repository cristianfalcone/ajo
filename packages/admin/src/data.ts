// The admin's tables over the kit's shared Kysely handle.

import { db as base } from 'ajo-kit/database'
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
	state: 'receiving' | 'deleting'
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
	/** The App's URL once the host confirms success, otherwise empty. */
	url: string
	/** `ready` or `pending <reason>` once the host confirms success, otherwise empty. */
	https: string
	finished: number
}

export type DB = Auth & { uploads: Upload; deployments: Deployment }

/** The shared Kysely instance the engine connects and migrates at start. */
export const db = () => base<DB>()
