import { Failure, type Request, type Response } from 'ajo-kit'
import { db, type Deployment, type Upload } from './data'
import { baseOf } from './group'
import { columns, pending, refresh, terminal } from './receipts'
import * as ops from './ops'
import * as uploads from './uploads'

const retention = 60 * 60 * 1000
let admitting = false
const missing = () => new Failure(404, 'Deployment not found')
const publicReceipt = ({ id, target, size, sha256, created, deadline, state, detail, version, finished }: Deployment) => ({ id, target, size, sha256, created, deadline, state, detail, version, finished })
const owned = async (req: Request) => {
	const identity = uploads.bearer(req)
	const id = req.params.id
	if (!/^[a-f0-9]{32}$/.test(id ?? '')) throw missing()
	const row = await db().selectFrom('deployments').select(columns).where('id', '=', id).where('user', '=', identity.user).where('token', '=', identity.token).executeTakeFirst()
	if (!row) return undefined
	await uploads.authorize(req, row)
	if (terminal(row) && row.finished <= Date.now() - retention) {
		await db().deleteFrom('deployments').where('id', '=', row.id).where('finished', '=', row.finished).execute()
		return undefined
	}
	return row
}

const dispatch = async (req: Request, res: Response, row: Deployment) => {
	const current = await refresh(row)
	if (terminal(current)) return current
	await uploads.reload(req, res, current)
	try { ops.deploy(current) }
	catch { throw new Failure(503, 'Host deployment submission could not be confirmed') }
	return current
}

const create = async (row: Upload) => {
	if (['admin', 'host'].includes(baseOf(row.target))) throw new Failure(403, 'This App requires an operator deployment')
	if (admitting) throw new Failure(503, 'Deployment admission is busy')
	admitting = true
	try {
		return await db().transaction().execute(async transaction => {
			await transaction.deleteFrom('deployments').where('state', 'not in', pending).where('finished', '<=', Date.now() - retention).execute()
			const retained = await transaction.selectFrom('deployments').select('user').execute()
			if (retained.length >= 256 || retained.filter(value => value.user === row.user).length >= 16) throw new Failure(429, 'Deployment receipt quota is full')
			const created = Date.now()
			if (row.expiry <= created) throw new Failure(410, 'Upload expired before submission')
			const intent: Deployment = { id: row.id, user: row.user, token: row.token, target: row.target, size: row.size, sha256: row.sha256, created, deadline: Math.floor(created / 1000) + 120, state: 'submitted', detail: 'awaiting_host', version: '', finished: 0 }
			await transaction.insertInto('deployments').values(intent).execute()
			return intent
		})
	} finally { admitting = false }
}

/** Submits a ready source once; explicit retries retain its original identity. */
export const submit = async (req: Request, res: Response) => {
	uploads.bearer(req)
	if (req.headers['transfer-encoding'] !== undefined || (req.headers['content-length'] !== undefined && req.headers['content-length'] !== '0')
		|| (req.body !== undefined && (!req.body || typeof req.body !== 'object' || Array.isArray(req.body) || Object.keys(req.body).length))) throw new Failure(400, 'Deployment submission takes no body')
	const existing = await owned(req)
	const row = existing
		? await dispatch(req, res, existing)
		: await uploads.handoff(req, async source => dispatch(req, res, await create(source)))
	return { status: terminal(row) ? 200 : 202, receipt: publicReceipt(row) }
}

/** Observes a bound host receipt without dispatching or retrying host work. */
export const get = async (req: Request) => {
	const existing = await owned(req)
	if (!existing) throw missing()
	return publicReceipt(await refresh(existing))
}
