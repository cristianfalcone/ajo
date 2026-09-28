import { Failure } from 'ajo-kit'
import { db, type Deployment } from './data'
import * as hostops from './hostops'

/** Stored deployment fields shared by receipt readers and submission. */
export const columns = ['id', 'user', 'token', 'target', 'size', 'sha256', 'created', 'deadline', 'state', 'detail', 'version', 'url', 'https', 'finished'] as const
/** Host work without a confirmed terminal outcome. */
export const pending: readonly Deployment['state'][] = ['submitted', 'running']
/** Whether a durable host outcome has settled this deployment. */
export const terminal = (row: Deployment) => !pending.includes(row.state)

/** Persists a bound host result without dispatch; concurrent readers cannot regress terminals. */
export const refresh = async (row: Deployment) => {
	if (terminal(row)) return row
	const read = hostops.receipt('deploy', row.id, row.target)
	if (read.kind === 'missing') return row
	if (read.kind === 'invalid') throw new Failure(503, 'Deployment receipt is unavailable or invalid')
	const { state, detail, version, url, https, generated } = read.record
	const observed = { state: state as Deployment['state'], detail, version: version ?? '', url: url ?? '', https: https ?? '', finished: state === 'running' ? 0 : generated * 1000 }
	const updated = await db().updateTable('deployments').set(observed).where('id', '=', row.id).where('state', 'in', pending).returning(columns).executeTakeFirst()
	return updated ?? await db().selectFrom('deployments').select(columns).where('id', '=', row.id).executeTakeFirstOrThrow()
}

/** Reconciles pending source pins without needing the originating credential. */
export const reconcile = async () => {
	const rows = await db().selectFrom('deployments').select(columns).where('state', 'in', pending).execute()
	for (const row of rows) await refresh(row)
}
