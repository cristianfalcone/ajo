// The read-side of the tenancy boundary: what a scoped developer's panel is
// allowed to carry over the wire. The write-side gate lives in operate.ts;
// this module partitions every projection a screen ships, so an App outside
// the viewer's claims never reaches their client — not as a row, not as an
// incident, not as the subject of the last operation. `undefined` visibility
// means the global grant: everything passes untouched.
//
// Server-only: `held` reads the team claims through the auth package, so
// this module must stay out of the client graph — handlers import it, pages
// never do. The filters themselves are pure, so tests exercise them alone.

import * as auth from 'ajo-kit-auth'
import type { Request } from 'ajo-kit'
import type { Incident } from './alerts'
import type { CertsRecord } from './certs'
import type { DomainsRecord } from './domains'
import type { ImagesRecord } from './images'
import type { OpsRecord } from './ops'
import type { Projection } from './projection'
import { TARGET, baseOf } from './group'

/** The Apps the signed-in account may see: `undefined` for the global
 * `apps:operate` grant, otherwise the Apps its teams claim. Page routes carry
 * only the session cookie; bearers authenticate `/api` alone. */
export async function held(req: Request): Promise<Set<string> | undefined> {
	if (!req.user) return new Set()
	if (auth.can(req.user.abilities, 'apps:operate')) return undefined
	const subjects = await auth.team.subjects(req.user.id)
	return new Set(subjects.filter(subject => subject.startsWith('app:')).map(subject => subject.slice(4)))
}

const admits = (visible: Set<string>, name: string) => visible.has(baseOf(name))

// Generated names use the trusted host suffix. Custom names require an exact
// active registry association; an unverified registration grants no cert visibility.
const certificate = (visible: Set<string>, name: string, host?: string, domains?: DomainsRecord) => {
	if (!host || name === host) return false
	if (!name.endsWith(`.${host}`)) return domains?.kind === 'ok' &&
		domains.record.rows.some(row => row.active && row.name === name && visible.has(row.app))
	const app = name.slice(0, -host.length - 1)
	return TARGET.test(app) && admits(visible, app)
}

/** A projection's rows, reduced to those whose `key` names one of the viewer's Apps. */
export const rows = <T extends { rows: unknown[] }>(record: Projection<T>, visible: Set<string> | undefined, key: (row: T['rows'][number]) => string): Projection<T> => {
	if (!visible || record.kind !== 'ok') return record
	return { ...record, record: { ...record.record, rows: record.record.rows.filter(row => admits(visible, key(row))) } }
}

/** The certs projection: a name's cert row travels only with its App. The
 * host's own certificate is the operator's business and matches no claim. */
export const certs = (record: CertsRecord, visible: Set<string> | undefined, host?: string, domains?: DomainsRecord): CertsRecord => {
	if (!visible || record.kind !== 'ok') return record
	return {
		...record,
		record: { ...record.record, rows: record.record.rows.filter(row => certificate(visible, row.name, host, domains)) },
	}
}

/** The last typed-operation result: another team's operation never reaches a
 * scoped client — absent, not redacted, so the screen renders the same
 * "no operations yet" it shows before the first one. */
export const ops = (record: OpsRecord, visible: Set<string> | undefined): OpsRecord => {
	if (!visible || record.kind !== 'ok') return record
	return admits(visible, record.record.app) ? record : { kind: 'missing' }
}

// A named image belongs to the App its repository names: deploy retags every
// arriving version localhost/<app>:v<epoch>. Dangling images carry no name at
// all, so for a scoped viewer they are nobody's — dropped, never guessed at.
const holder = (repository: string) => repository.slice(repository.lastIndexOf('/') + 1)

/** The images projection, reduced to the viewer's Apps' named versions. */
export const images = (record: ImagesRecord, visible: Set<string> | undefined): ImagesRecord => {
	const scoped = rows(record, visible, row => holder(row.repository))
	return visible && scoped.kind === 'ok' ? { ...scoped, record: { ...scoped.record, dangling: [] } } : scoped
}

// The watchdog's incident keys are structured: `app:`, `cert:` and `preview:`
// name the thing that broke, everything else (projection health, disk,
// memory, security, backup) is the host operator's alone.
const NAMED = /^(app|cert|preview):(.+)$/

/** The incidents a scoped viewer may see: their Apps breaking, nothing else. */
export const incidents = (list: Incident[], visible: Set<string> | undefined, host?: string, domains?: DomainsRecord): Incident[] => {
	if (!visible) return list
	return list.filter(incident => {
		const named = NAMED.exec(incident.key)
		return named !== null && (named[1] === 'cert' ? certificate(visible, named[2], host, domains) : admits(visible, named[2]))
	})
}
