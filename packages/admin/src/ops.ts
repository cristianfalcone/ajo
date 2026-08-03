// The admin's side of the typed operations channel. Requests go out as one
// TSV line into the FIFO the deploy may or may not have mounted — the mount
// IS the capability, so `available()` is an existence test, not a config
// flag. Results come back as a projection the handler already watches; this
// module only knows how to parse one.
//
// The client validates with the same closed set and patterns the host agent
// enforces. Not because the agent needs the help — it refuses everything
// malformed on its own — but because a request this side can prove invalid
// should fail here, now, with a message, instead of as a refused row a
// moment later.

import { randomBytes } from 'node:crypto'
import { closeSync, constants, existsSync, openSync, writeSync } from 'node:fs'

const FIFO = process.env.AJO_OPS_FIFO ?? '/ajo/ops/requests'

export const VERBS = ['start', 'stop', 'restart', 'remove', 'activate'] as const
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
export const available = () => existsSync(FIFO)

const NAME = /^[a-z0-9-]{1,32}$/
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
	if (!NAME.test(app) || app.startsWith('-') || app.endsWith('-')) throw new Error(`invalid app name`)
	if (verb === 'activate') {
		if (arg === undefined || !TAG.test(arg)) throw new Error('invalid version tag')
	} else if (arg !== undefined) {
		throw new Error(`${verb} takes no argument`)
	}
	if (!available()) throw new Error('the operations capability is not mounted')

	const id = randomBytes(8).toString('hex')
	const line = arg === undefined
		? `ajo.ops.request/v1\t${id}\t${verb}\t${app}\n`
		: `ajo.ops.request/v1\t${id}\t${verb}\t${app}\t${arg}\n`

	// O_NONBLOCK: an open that would otherwise wait for a reader fails with
	// ENXIO instead. One write, well under PIPE_BUF, atomic by contract.
	const fd = openSync(FIFO, constants.O_WRONLY | constants.O_NONBLOCK)
	try {
		writeSync(fd, line)
	} finally {
		closeSync(fd)
	}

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
