// Parse port claims and derive App URLs from host and certificate state.

import { LISTED } from './group'
import { table, type Projection, type Table } from './projection'

import type { CertsRecord } from './certs'

/** One claim: an App and the loopback port its name keeps for life. */
export type PortRow = {
	app: string
	port: number
}

/** The `ajo.ports.state/v1` projection, parsed whole. */
export type PortsState = Table<PortRow>
export type PortsRecord = Projection<PortsState>

export const PORTS_SCHEMA = 'ajo.ports.state/v1'

// The exact closed range the host claims from (the guest's port_valid);
// anything else is drift.
const valid = (port: string) => /^[1-9][0-9]{3}$/.test(port) && Number(port) >= 8080 && Number(port) <= 9079

export const parsePortsState = (text: string): PortsRecord => {
	const seen = new Set<string>()
	const taken = new Set<string>()
	return table(text, PORTS_SCHEMA, {
		results: ['ready', 'degraded'],
		fields: { port: 3 },
		empty: true,
		row: ([, app, port]) => {
			// A registry with two claims for one App, or one port for two Apps,
			// is not a registry: reject whole rather than pick a winner.
			if (!LISTED.test(app) || !valid(port) || seen.has(app) || taken.has(port)) return undefined
			seen.add(app)
			taken.add(port)
			return { app, port: Number(port) }
		},
	})
}

/**
 * The App's canonical URL is derived from its claim and the host's public
 * name: the App on the host's own port uses the host name; every other App
 * uses `<app>.<host>`. Undefined when either half is unknown — never guessed.
 */
export const urlOf = (app: string, port: number | undefined, hostname: string | undefined) => {
	if (!hostname || port === undefined) return undefined
	return port === 8080 ? `https://${hostname}` : `https://${app}.${hostname}`
}

type LinkState = 'ready' | 'arriving' | 'unknown'

/**
 * Whether the derived URL serves yet. The claim makes the URL derivable the
 * moment deploy starts, but vhost and certificate land later, and a link must
 * not point at nothing meanwhile. The certs projection is the host's own word
 * for that last mile: a name it has issued for serves; a name it has never
 * issued for does not, and says so as `arriving`. A failed row still links when older
 * material exists (renewal failing is the alert system's story, not the
 * link's) — only `no_material` means there is nothing behind the name.
 * Without a readable projection there is no word either way: `unknown`
 * keeps the link live rather than inventing an `arriving` that would never
 * clear on a host that predates the projection.
 */
export const linkStateOf = (app: string, port: number, hostname: string, certs: CertsRecord): LinkState => {
	if (certs.kind !== 'ok') return 'unknown'
	const name = port === 8080 ? hostname : `${app}.${hostname}`
	const row = certs.record.rows.find(cert => cert.name === name)
	if (!row) return 'arriving'
	return row.detail === 'no_material' ? 'arriving' : 'ready'
}
