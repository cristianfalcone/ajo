// Parse the host's security findings without performing package or network I/O.

import { table, type Projection, type Table } from './projection'

/** One known vulnerability with a fix the host does not have. */
export type Finding = {
	package: string
	installed: string
	fixed: string
	/** The advisory id verbatim: CVE-…, GHSA-…, XSA-… — never interpreted. */
	advisory: string
}

/** The `ajo.security.state/v1` projection, parsed whole. */
export type SecurityState = Table<Finding>
export type SecurityRecord = Projection<SecurityState>

export const SECURITY_SCHEMA = 'ajo.security.state/v1'

// apk package names and versions; permissive on purpose inside a closed
// alphabet — apk owns these grammars, this only refuses garbage and tabs.
const PACKAGE = /^[a-z0-9][a-z0-9._+-]{0,127}$/
const VERSION = /^[A-Za-z0-9._+~-]{1,128}$/
const ADVISORY = /^[A-Za-z0-9:-]{2,64}$/

export const parseSecurityState = (text: string): SecurityRecord => {
	const seen = new Set<string>()
	return table(text, SECURITY_SCHEMA, {
		results: ['ready', 'degraded'],
		reason: /^[a-z_]{1,64}$/,
		fields: { finding: 5 },
		empty: true,
		row: ([, name, installed, fixed, advisory]) => {
			const key = `${name}\t${fixed}\t${advisory}`
			if (!PACKAGE.test(name) || !VERSION.test(installed) || !VERSION.test(fixed) || !ADVISORY.test(advisory) || seen.has(key)) return undefined
			seen.add(key)
			return { package: name, installed, fixed, advisory }
		},
	})
}
