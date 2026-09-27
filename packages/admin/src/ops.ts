// Submit typed lifecycle and deployment requests, and read the lifecycle
// receipts the host answers with. The mounted FIFO grants access; server
// authorization controls its use.

import { listDirectory } from 'ajo-admin-host'
import { Failure } from 'ajo-kit'
import type { Deployment } from './data'
import { RECEIPTS } from './files'
import { TARGET } from './group'
import * as hostops from './hostops'

export const VERBS = ['start', 'stop', 'restart', 'remove', 'activate', 'update'] as const

// The minted version shape, the same pattern the agent holds it to: v plus
// a no-leading-zero number.
const TAG = /^v[1-9][0-9]*$/
const NAME = /^ops\.([A-Za-z0-9-]{1,64})\.json$/

/**
 * Writes one typed request and returns its id. A provably invalid request is
 * a 400. `arg` exists for exactly one verb: activate carries the version tag
 * to switch to, and every other verb refuses one, because a silently dropped
 * argument would leave the caller believing it took effect.
 */
export function request(verb: string, app: string, arg?: string): string {
	if (!(VERBS as readonly string[]).includes(verb)) throw new Failure(400, `unknown verb: ${verb}`)
	if (!TARGET.test(app)) throw new Failure(400, 'invalid app name')
	// update is the one host-scoped verb: its target is the literal `host`,
	// never an App; the agent enforces the same equality on its side.
	if (verb === 'update' && app !== 'host') throw new Failure(400, 'update targets the host')
	if (verb === 'activate') {
		if (arg === undefined || !TAG.test(arg)) throw new Failure(400, 'invalid version tag')
	} else if (arg !== undefined) {
		throw new Failure(400, `${verb} takes no argument`)
	}

	const id = hostops.id()
	hostops.send(arg === undefined
		? `ajo.ops.request/v1\t${id}\t${verb}\t${app}\n`
		: `ajo.ops.request/v1\t${id}\t${verb}\t${app}\t${arg}\n`)
	return id
}

/** Every lifecycle receipt the host retains, newest first. Unreadable ones are skipped. */
export function receipts(): hostops.Receipt[] {
	let names: string[]
	try { names = listDirectory(RECEIPTS) } catch { return [] }
	const found: hostops.Receipt[] = []
	for (const name of names) {
		const id = NAME.exec(name)?.[1]
		const read = id === undefined ? undefined : hostops.receipt('ops', id)
		if (read?.kind === 'ok' && typeof read.record.operation === 'string') found.push(read.record)
	}
	return found.sort((a, b) => b.generated - a.generated)
}

/** Sends one immutable deployment tuple, as stored by a validated reservation, with its stable upload identity. */
export function deploy(row: Pick<Deployment, 'id' | 'target' | 'size' | 'sha256' | 'deadline'>): void {
	hostops.send(`ajo.deploy.request/v1\t${row.id}\t${row.target}\t${row.size}\t${row.sha256}\t${row.deadline}\n`)
}
