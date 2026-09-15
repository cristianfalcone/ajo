// Submit validated FIFO requests and parse the separately published host result.
// The mounted FIFO grants access; server authorization controls its use.

import { randomBase64Url, sha256Hex } from 'ajo-kit/platform'
import { env, stat, writePipe } from 'ajo-admin-host'
import type { Deployment } from './data'

const FIFO = env.get('AJO_OPS_FIFO') ?? '/ajo/ops/requests'

export const VERBS = ['start', 'stop', 'restart', 'remove', 'activate', 'update'] as const
export type Verb = typeof VERBS[number]

export type OpsRecord =
	| { kind: 'missing' }
	| { kind: 'invalid'; schema: string }
	| {
		kind: 'ok'
		record: {
			generated: number
			id: string
			verb: string
			app: string
			status: 'ok' | 'refused' | 'failed'
			detail: string
		}
	}

/** True when the deploy handed this container the request FIFO. */
export const available = () => {
	try { stat(FIFO); return true }
	catch { return false }
}

// An App or one environment of it: `<app>` or `<env>.<app>`, at most one
// dot, each segment lowercase alphanumerics with interior hyphens — the
// grammar the host agent and the detail route hold names to.
const NAME = /^[a-z0-9](?:[a-z0-9-]{0,30}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,30}[a-z0-9])?)?$/
// The minted version shape, the same pattern the agent holds it to: v plus
// a no-leading-zero number.
const TAG = /^v[1-9][0-9]*$/

/**
 * Writes one typed request and returns its id. Throws with a reason when the
 * arguments are provably invalid, the capability is absent, or the agent is
 * not listening (ENXIO: a FIFO with no reader refuses a non-blocking open —
 * exactly the honest failure, and better than blocking a loader forever).
 *
 * `arg` exists for exactly one verb: activate carries the version tag to
 * switch to; every other verb refuses one — a silently dropped argument
 * would leave the caller believing it took effect.
 */
export function request(verb: string, app: string, arg?: string): string {
	if (!(VERBS as readonly string[]).includes(verb)) throw new Error(`unknown verb: ${verb}`)
	if (!NAME.test(app)) throw new Error(`invalid app name`)
	// update is the one host-scoped verb: its target is the literal `host`,
	// never an App — the agent enforces the same equality on its side.
	if (verb === 'update' && app !== 'host') throw new Error('update targets the host')
	if (verb === 'activate') {
		if (arg === undefined || !TAG.test(arg)) throw new Error('invalid version tag')
	} else if (arg !== undefined) {
		throw new Error(`${verb} takes no argument`)
	}
	if (!available()) throw new Error('the operations capability is not mounted')

	const id = sha256Hex(randomBase64Url(32)).slice(0, 16)
	const line = arg === undefined
		? `ajo.ops.request/v1\t${id}\t${verb}\t${app}\n`
		: `ajo.ops.request/v1\t${id}\t${verb}\t${app}\t${arg}\n`

	// Both faces perform one non-blocking write, well under PIPE_BUF. A FIFO
	// with no reader therefore fails honestly with ENXIO instead of hanging.
	writePipe(FIFO, line)

	return id
}

/** Parses the ops result projection, fail-closed like every other parser. */
export function parseOpsResult(text: string): OpsRecord {
	const rows = new Map<string, string>()

	for (const line of text.split('\n')) {
		if (!line) continue
		const tab = line.indexOf('\t')
		if (tab === -1) return { kind: 'invalid', schema: '' }
		rows.set(line.slice(0, tab), line.slice(tab + 1))
	}

	if (rows.get('schema') !== 'ajo.ops.result/v1') {
		return { kind: 'invalid', schema: rows.get('schema') ?? '' }
	}

	const generated = Number(rows.get('generated'))
	const id = rows.get('id') ?? ''
	const verb = rows.get('verb') ?? ''
	const app = rows.get('app') ?? ''
	const status = rows.get('status') ?? ''
	const detail = rows.get('detail') ?? ''

	if (!Number.isInteger(generated) || generated <= 0) return { kind: 'invalid', schema: 'ajo.ops.result/v1' }
	if (status !== 'ok' && status !== 'refused' && status !== 'failed') {
		return { kind: 'invalid', schema: 'ajo.ops.result/v1' }
	}

	return { kind: 'ok', record: { generated, id, verb, app, status, detail } }
}


/** Sends one immutable deployment tuple with its stable upload identity. */
export function deploy(row: Pick<Deployment, 'id' | 'target' | 'size' | 'sha256' | 'deadline'>): void {
	if (!/^[a-f0-9]{32}$/.test(row.id) || !NAME.test(row.target)
		|| !Number.isSafeInteger(row.size) || row.size < 1 || row.size > 134217728
		|| !/^[a-f0-9]{64}$/.test(row.sha256) || !Number.isSafeInteger(row.deadline) || row.deadline < 1) {
		throw new Error('Invalid deployment request')
	}
	if (!available()) throw new Error('The operations capability is not mounted')
	writePipe(FIFO, `ajo.deploy.request/v1\t${row.id}\t${row.target}\t${row.size}\t${row.sha256}\t${row.deadline}\n`)
}
