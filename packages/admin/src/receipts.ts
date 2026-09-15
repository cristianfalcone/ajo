import { Failure } from 'ajo-kit'
import { env, listDirectory, readText, stat } from 'ajo-admin-host'
import { db, type Deployment } from './data'
import { dirname, join } from './path'

/** Stored deployment fields shared by receipt readers and submission. */
export const columns = ['id', 'user', 'token', 'target', 'size', 'sha256', 'created', 'deadline', 'state', 'detail', 'version', 'finished'] as const
/** Host work without a confirmed terminal outcome. */
export const pending: readonly Deployment['state'][] = ['submitted', 'running']
const unavailable = () => new Failure(503, 'Deployment receipt is unavailable or invalid')
/** Whether a durable host outcome has settled this deployment. */
export const terminal = (row: Deployment) => !pending.includes(row.state)
const number = (text: string, zero = false) => (zero ? /^(0|[1-9][0-9]*)$/ : /^[1-9][0-9]*$/).test(text) && Number.isSafeInteger(Number(text))
const fields = ['schema', 'id', 'target', 'size', 'sha256', 'deadline', 'generated', 'state', 'detail', 'version', 'finished']

const parse = (text: string, row: Deployment): Pick<Deployment, 'state' | 'detail' | 'version' | 'finished'> => {
	const lines = text.split('\n')
	if (lines.at(-1) === '') lines.pop()
	const record: Record<string, string> = Object.create(null)
	for (const line of lines) {
		const pair = line.split('\t')
		if (pair.length !== 2 || !fields.includes(pair[0]) || Object.hasOwn(record, pair[0])) throw unavailable()
		record[pair[0]] = pair[1]
	}
	if (fields.some(field => !Object.hasOwn(record, field)) || record.schema !== 'ajo.deploy.result/v1'
		|| record.id !== row.id || record.target !== row.target || record.sha256 !== row.sha256
		|| record.size !== String(row.size)
		|| record.deadline !== String(row.deadline)
		|| !number(record.generated) || Number(record.generated) < Math.floor(row.created / 1000) || Number(record.generated) > Math.floor(Date.now() / 1000)
		|| !number(record.finished, true) || Number(record.finished) > Number(record.generated)
		|| !['running', 'succeeded', 'failed', 'refused', 'interrupted'].includes(record.state)
		|| !/^[a-z][a-z0-9_]{0,79}$/.test(record.detail)
		|| (record.version !== '' && !/^v[1-9][0-9]{0,11}$/.test(record.version))) throw unavailable()
	if (record.state === 'running' ? record.finished !== '0' : Number(record.finished) < Math.max(1, Math.floor(row.created / 1000))) throw unavailable()
	if (record.state === 'succeeded' && record.version === '') throw unavailable()
	return { state: record.state as Deployment['state'], detail: record.detail, version: record.version, finished: Number(record.finished) * 1000 }
}

// Listing distinguishes an absent receipt from IO failure on engines without errno.
const directory = () => join(dirname(env.get('AJO_OPS_FIFO') ?? '/ajo/ops/requests'), 'deploy')
const receipt = (row: Deployment, names?: readonly string[]) => {
	const name = `${row.id}.tsv`
	try {
		if (!(names ?? listDirectory(directory())).includes(name)) return undefined
		const path = join(directory(), name)
		const info = stat(path)
		if (info.type !== 'file' || info.size > 8192) throw unavailable()
		return parse(readText(path, { maxBytes: 8192 }), row)
	} catch { throw unavailable() }
}

/** Persists a bound host result without dispatch; concurrent readers cannot regress terminals. */
export const refresh = async (row: Deployment, names?: readonly string[]) => {
	if (terminal(row)) return row
	const observed = receipt(row, names)
	if (!observed) return row
	const updated = await db().updateTable('deployments').set(observed).where('id', '=', row.id).where('state', 'in', pending).returning(columns).executeTakeFirst()
	return updated ?? await db().selectFrom('deployments').select(columns).where('id', '=', row.id).executeTakeFirstOrThrow()
}

/** Reconciles pending source pins without needing the originating credential. */
export const reconcile = async () => {
	const rows = await db().selectFrom('deployments').select(columns).where('state', 'in', pending).execute()
	if (!rows.length) return
	const names = listDirectory(directory())
	for (const row of rows) await refresh(row, names)
}
