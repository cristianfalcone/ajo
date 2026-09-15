// Parse port claims and derive App URLs from host and certificate state.

import { projection } from './projection'

import type { CertsRecord } from './certs'

/** One claim: an App and the loopback port its name keeps for life. */
export type PortRow = {
	app: string
	port: number
}

/** The `ajo.ports.state/v1` projection, parsed whole. */
export type PortsState = {
	generated: number
	result: string
	reason: string
	ports: PortRow[]
}

export type PortsRecord =
	| { kind: 'missing' }
	| { kind: 'invalid'; schema: string }
	| { kind: 'ok'; record: PortsState }

export const PORTS_SCHEMA = 'ajo.ports.state/v1'

const RESULTS = ['ready', 'degraded']
// A name is `<app>` or `<env>.<app>`: one dot at most, every segment a valid
// label — the same shape port-claim enforces at birth.
const APP = /^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]*[a-z0-9])?)?$/
// The exact closed range the host claims from; anything else is drift.
const PORT = /^80[8-9][0-9]$/

export const parsePortsState = (text: string): PortsRecord => {
	const content = projection(text, PORTS_SCHEMA)
	if (content.kind === 'invalid') return content
	const { header } = content
	const reject = (): PortsRecord => ({ kind: 'invalid', schema: PORTS_SCHEMA })

	if (!RESULTS.includes(header.result)) return reject()
	if (header.result === 'ready' && header.reason !== '') return reject()
	if (header.result === 'degraded' && header.reason === '') return reject()

	const seen = new Set<string>()
	const taken = new Set<string>()
	const ports: PortRow[] = []
	for (const line of content.rows) {
		const fields = line.split('\t')
		if (fields.length !== 3 || fields[0] !== 'port') return reject()
		const [, app, port] = fields
		if (!APP.test(app)) return reject()
		if (!PORT.test(port)) return reject()
		// A registry with two claims for one App, or one port for two Apps,
		// is not a registry: reject whole rather than pick a winner.
		if (seen.has(app) || taken.has(port)) return reject()
		seen.add(app)
		taken.add(port)
		ports.push({ app, port: Number(port) })
	}
	if (header.result === 'degraded' && ports.length > 0) return reject()

	return {
		kind: 'ok',
		record: {
			generated: Number(header.generated),
			result: header.result,
			reason: header.reason,
			ports,
		},
	}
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

export type LinkState = 'ready' | 'arriving' | 'unknown'

/**
 * Whether the derived URL serves yet. The claim makes the URL derivable the
 * moment deploy starts, but vhost and certificate land later — a window the
 * screen used to paper over with a clickable link to nothing (live
 * 2026-08-10). The certs projection is the host's own word for that last
 * mile: a name it has issued for serves; a name it has never issued for
 * does not, and says so as `arriving`. A failed row still links when older
 * material exists (renewal failing is the alert system's story, not the
 * link's) — only `no_material` means there is nothing behind the name.
 * Without a readable projection there is no word either way: `unknown`
 * keeps the link live rather than inventing an `arriving` that would never
 * clear on a host that predates the projection.
 */
export const linkStateOf = (app: string, port: number, hostname: string, certs: CertsRecord): LinkState => {
	if (certs.kind !== 'ok') return 'unknown'
	const name = port === 8080 ? hostname : `${app}.${hostname}`
	const row = certs.record.certs.find(cert => cert.name === name)
	if (!row) return 'arriving'
	return row.detail === 'no_material' ? 'arriving' : 'ready'
}
