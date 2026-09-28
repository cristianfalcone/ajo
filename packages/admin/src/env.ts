// App configuration requests, views and receipts. Values cross only inside the
// private request file; the host validates the request whole, a view lists
// names and a receipt carries none.

import { listDirectory, writeBytesCreate } from 'ajo-admin-host'
import { CONFIG, watch } from './files'
import { APP, reserved } from './group'
import * as hostops from './hostops'
import { join } from './path'

const REQUESTS = join(CONFIG, 'requests')
const VIEWS = join(CONFIG, 'views')
const HEX = /^[a-f0-9]{32}$/
const NAME = /^[A-Z][A-Z0-9_]{0,63}$/
const PROTECTED = /^(?:APP_URL|NODE_ENV|HOST|PORT|TRUST_PROXY|DATABASE_PATH|AJO_.*)$/

export type View = { schema: 'ajo.env.view/v1'; target: string; revision: string; present: boolean; names: string[]; applied: boolean; generated: number }
export type Change = { name: string; value: string }
export type RequestData = { actor: string; deadline: number; id: string; remove: string[]; revision: string; schema: 'ajo.env.request/v1'; set: Change[]; target: string }

/** A production App: the only configuration target. */
export const target = (value: unknown): value is string => typeof value === 'string' && APP.test(value) && !reserved.includes(value)
/** A name a caller may set or remove: the grammar, minus the platform's protected names. */
export const name = (value: unknown): value is string => typeof value === 'string' && NAME.test(value) && !PROTECTED.test(value)
/** An attempt or revision id: 32 lowercase hex. */
export const id = (value: unknown): value is string => typeof value === 'string' && HEX.test(value)

const parseView = (value: unknown, expected: string): View | undefined => {
	const view = value as View | null
	return view !== null && typeof view === 'object' && view.target === expected && id(view.revision) &&
		typeof view.present === 'boolean' && typeof view.applied === 'boolean' && Number.isSafeInteger(view.generated) &&
		Array.isArray(view.names) && view.names.every(entry => typeof entry === 'string') ? view : undefined
}

/**
 * The App's private configuration view: names and the applied revision, never
 * values. A name with no container is applied: its first deployment reads it.
 * Missing until the App is first configured or deployed; a request made
 * without a view carries an empty revision.
 */
export const view = (app: string) => hostops.read(join(VIEWS, `${app}.json`), 16_384, value => parseView(value, app))
/** The production Apps the host publishes a configuration view for, sorted;
 * undefined when the views cannot be listed. */
export const configured = (): string[] | undefined => {
	try { return listDirectory(VIEWS).filter(file => file.endsWith('.json')).map(file => file.slice(0, -5)).filter(target) }
	catch (error) { return hostops.missing(error) ? [] : undefined }
}
/** The host's receipt for one configuration attempt of this App. */
export const result = (attempt: string, app: string) => hostops.receipt('config', attempt, app)
/** Whether the deploy mounted the request channel, its spool and the views. */
export const available = () => hostops.mounted(REQUESTS, VIEWS)

// The host compares the request byte for byte with jq's ASCII rendering of it.
const ascii = (text: string) => text.replace(/[\u007f-\uffff]/g, unit => `\\u${unit.charCodeAt(0).toString(16).padStart(4, '0')}`)

/**
 * Writes the private request file, then its FIFO line. The id and target name
 * the file; protected names never leave the admin. The host validates the
 * rest and answers a malformed request with a refused receipt.
 */
export const dispatch = (request: RequestData) => {
	if (!id(request.id) || !target(request.target) ||
		![...request.set.map(row => row.name), ...request.remove].every(name)) throw new TypeError('Invalid configuration request')
	const bytes = new TextEncoder().encode(ascii(JSON.stringify(request)) + '\n')
	if (bytes.length > 65_536) throw new RangeError('Configuration request exceeds 64 KiB')
	writeBytesCreate(join(REQUESTS, `${request.id}.json`), bytes)
	hostops.send(`ajo.env.request/v1\t${request.id}\t${request.target}\n`)
}

const active = new Set<string>()
watch(VIEWS, () => [...active].map(value => `app-config:${value}`), 0)
export const observe = (value: string) => { if (target(value)) active.add(value) }
