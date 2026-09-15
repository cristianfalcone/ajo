import * as auth from 'ajo-kit-auth'
import { Failure, type Request, type Response } from 'ajo-kit'
import { randomBase64Url, sha256Hex } from 'ajo-kit/platform'
import { env, listDirectory, makeDirectory, readBytes, removeFile, sha256Files, stat, statfs, writeBytesCreate } from 'ajo-admin-host'
import { db, type Deployment, type Upload } from './data'
import { baseOf } from './group'
import { join } from './path'
import { pending, reconcile } from './receipts'

/** Receiver bounds apply to retained files, including completed uploads. */
export const limits = { chunk: 512 * 1024, size: 128 * 1024 * 1024, account: 1, total: 4, lifetime: 15 * 60 * 1000, reserve: 64 * 1024 * 1024 } as const
const ID = /^[a-f0-9]{32}$/
const HASH = /^[a-f0-9]{64}$/
const TARGET = /^[a-z0-9](?:[a-z0-9-]{0,30}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,30}[a-z0-9])?)?$/
const SUBJECT = /^app:[a-z0-9](?:[a-z0-9-]{0,30}[a-z0-9])?$/
const FILE = /^([a-f0-9]{32})-(0|[1-9][0-9]*)$/
const columns = ['id', 'user', 'token', 'target', 'size', 'sha256', 'offset', 'state', 'created', 'expiry'] as const
const directory = () => join(env.get('AJO_DATA') ?? '/ajo/data', 'uploads')
const file = (id: string, index: number) => join(directory(), `${id}-${index}`)
const length = (row: Upload, index: number) => Math.min(limits.chunk, row.size - index * limits.chunk)
const files = (row: Upload) => Array.from({ length: Math.ceil(row.offset / limits.chunk) }, (_, index) => ({ path: file(row.id, index), size: length(row, index) }))
const unavailable = () => new Failure(503, 'Upload storage is unavailable')
const conflict = () => new Failure(409, 'Upload is busy or its offset has changed')
const missing = () => new Failure(404, 'Upload not found')
const busy = new Set<string>()
let cleaning = false
let admitting = false
let recovered = false
const pinned = async (id: string) => !!await db().selectFrom('deployments').select('id').where('id', '=', id).where('state', 'in', pending).executeTakeFirst()

/** Only the originating App-scoped bearer can reach this receiver. */
export const bearer = (req: Request) => {
	auth.authorize(req)
	if (!req.token || typeof req.token.subject !== 'string' || !SUBJECT.test(req.token.subject)) {
		throw new Failure(403, 'An App-scoped deployment token is required')
	}
	return { user: req.user!.id, token: req.token.id }
}

/** Rechecks the originating identity and its current authority over the frozen target. */
export const authorize = async (req: Request, row: Pick<Upload, 'user' | 'token' | 'target'>) => {
	const identity = bearer(req)
	if (row.user !== identity.user || row.token !== identity.token) throw missing()
	await auth.admit(req, `app:${baseOf(row.target)}`, 'apps:deploy')
}

/** Reloads the credential and current grants before committing deferred work. */
export const reload = async (req: Request, res: Response, row: Pick<Upload, 'user' | 'token' | 'target'>) => {
	await auth.wares.session()(req, res, () => {})
	await authorize(req, row)
}

const metadata = (row: Upload) => ({ id: row.id, target: row.target, size: row.size, sha256: row.sha256, offset: row.offset, state: row.state, created: row.created, expiry: row.expiry, limits })

const leaves = () => {
	const names = listDirectory(directory())
	for (const name of names) {
		const match = FILE.exec(name)
		if (!match || Number(match[2]) >= limits.size / limits.chunk || stat(join(directory(), name)).type !== 'file') throw unavailable()
	}
	return names
}

// Keep the reservation until every protocol-owned file has been removed.
const discard = async (row: Upload) => {
	await db().updateTable('uploads').set({ state: 'deleting' }).where('id', '=', row.id).execute()
	for (const name of leaves()) if (name.startsWith(`${row.id}-`)) removeFile(join(directory(), name))
	await db().deleteFrom('uploads').where('id', '=', row.id).execute()
}

const valid = (row: Upload) => ID.test(row.id) && HASH.test(row.token) && TARGET.test(row.target) && HASH.test(row.sha256)
	&& Number.isSafeInteger(row.user) && row.user > 0
	&& Number.isSafeInteger(row.size) && row.size > 0 && row.size <= limits.size
	&& Number.isSafeInteger(row.offset) && row.offset >= 0 && row.offset <= row.size
	&& (row.offset === row.size || row.offset % limits.chunk === 0)
	&& ['receiving', 'ready', 'deleting'].includes(row.state) && (row.state !== 'ready' || row.offset === row.size)
	&& Number.isSafeInteger(row.created) && row.expiry === row.created + limits.lifetime

// A single admin instance owns this spool. Refuse competing maintenance/admission instead of
// accumulating waiting requests; active bounded body readers keep their files.
const prepare = async () => {
	if (cleaning || admitting) throw unavailable()
	cleaning = true
	// Keep sources protected even when their active request finishes during cleanup.
	const protectedIds = new Set(busy)
	try {
		try { makeDirectory(directory()) }
		catch (error) {
			if (stat(directory()).type !== 'directory') throw error
		}
		const rows = await db().selectFrom('uploads').select(columns).limit(limits.total + 1).execute()
		if (rows.length > limits.total || rows.some(row => !valid(row))) throw unavailable()
		await reconcile()
		for (const row of await db().selectFrom('deployments').select('id').where('state', 'in', pending).execute()) protectedIds.add(row.id)
		const names = leaves()
		for (const name of names) {
			const match = FILE.exec(name)!
			if (protectedIds.has(match[1])) continue
			const row = rows.find(row => row.id === match[1])
			if (!row || Number(match[2]) >= Math.ceil(row.offset / limits.chunk)) removeFile(join(directory(), name))
		}
		for (const row of rows) {
			if (protectedIds.has(row.id)) continue
			if (row.state === 'deleting' || row.expiry <= Date.now()) {
				await discard(row)
				continue
			}
			if (!recovered) {
				const stored = files(row)
				let intact = true
				try {
					intact = stored.every(item => stat(item.path).type === 'file' && stat(item.path).size === item.size)
					if (intact && row.state === 'ready') intact = sha256Files(stored) === row.sha256
				} catch { intact = false }
				if (!intact) await discard(row)
			}
		}
		recovered = true
	} catch {
		recovered = false
		throw unavailable()
	} finally {
		cleaning = false
	}
}

const owned = async (req: Request) => {
	const identity = bearer(req)
	const id = req.params.id
	if (!ID.test(id ?? '')) throw missing()
	const row = await db().selectFrom('uploads').select(columns)
		.where('id', '=', id).where('user', '=', identity.user).where('token', '=', identity.token).executeTakeFirst()
	if (!row) throw missing()
	await authorize(req, row)
	return row
}

const active = async (row: Upload) => {
	if (row.expiry <= Date.now()) {
		await discard(row)
		throw new Failure(410, 'Upload expired')
	}
	if (row.state === 'deleting') throw new Failure(410, 'Upload is being removed')
}

const access = async <T>(req: Request, work: (row: Upload) => Promise<T>, write = false) => {
	bearer(req)
	await prepare()
	const row = await owned(req)
	if (cleaning) throw unavailable()
	if (busy.has(row.id)) throw conflict()
	busy.add(row.id)
	try {
		const current = await owned(req)
		if (await pinned(current.id)) {
			if (write) throw new Failure(409, 'Upload is pinned by a pending deployment')
		} else await active(current)
		return await work(current)
	} finally { busy.delete(row.id) }
}

/** Reserves space for one immutable upload, never a deployment. */
export const create = async (req: Request) => {
	const identity = bearer(req)
	const input: unknown = req.body
	if (!input || typeof input !== 'object' || Array.isArray(input)) throw new Failure(400, 'Invalid upload metadata')
	const { target, size, sha256 } = input as Record<string, unknown>
	if (Object.keys(input).some(key => !['target', 'size', 'sha256'].includes(key))
		|| typeof target !== 'string' || !TARGET.test(target)
		|| typeof size !== 'number' || !Number.isSafeInteger(size) || size < 1
		|| typeof sha256 !== 'string' || !HASH.test(sha256)) throw new Failure(400, 'Invalid upload metadata')
	if (size > limits.size) throw new Failure(413, 'Upload exceeds the artifact limit')
	await auth.admit(req, `app:${baseOf(target)}`, 'apps:deploy')
	await prepare()
	if (cleaning || admitting) throw unavailable()
	admitting = true
	try {
		return await db().transaction().execute(async transaction => {
			const rows = await transaction.selectFrom('uploads').select(['user', 'size', 'offset']).execute()
			if (rows.length >= limits.total || rows.filter(row => row.user === identity.user).length >= limits.account) {
				throw new Failure(429, 'Upload quota is full')
			}
			const free = statfs(directory()).freeBytes
			const pending = rows.reduce((sum, row) => sum + row.size - row.offset, 0)
			if (!Number.isSafeInteger(free) || free < limits.reserve + pending + size) throw new Failure(507, 'Insufficient upload storage')
			const created = Date.now()
			const row: Upload = { id: sha256Hex(randomBase64Url(16)).slice(0, 32), ...identity, target, size, sha256, offset: 0, state: 'receiving', created, expiry: created + limits.lifetime }
			await transaction.insertInto('uploads').values(row).execute()
			return metadata(row)
		})
	} finally { admitting = false }
}

/** Reads the originating credential's upload receipt without exposing storage. */
export const get = (req: Request) => access(req, async row => metadata(row))

/** Accepts one bounded chunk or an exact retry of the last committed chunk. */
export const put = (req: Request, res: Response) => access(req, async row => {
	const type = req.headers['content-type']
	if (typeof type !== 'string' || type.toLowerCase() !== 'application/octet-stream' || req.headers['content-encoding'] !== undefined) throw new Failure(415, 'Use application/octet-stream without content encoding')
	const raw = req.headers['upload-offset']
	if (typeof raw !== 'string' || !/^(0|[1-9][0-9]*)$/.test(raw) || !Number.isSafeInteger(Number(raw))) throw new Failure(400, 'Invalid Upload-Offset')
	const offset = Number(raw)
	const last = row.offset > 0 ? Math.floor((row.offset - 1) / limits.chunk) * limits.chunk : -1
	const retry = offset === last
	if (!retry && (offset !== row.offset || row.offset === row.size || row.state !== 'receiving')) throw conflict()
	const expected = Math.min(limits.chunk, row.size - offset)
	const declared = req.headers['content-length']
	if (declared !== undefined && (typeof declared !== 'string' || !/^[1-9][0-9]*$/.test(declared) || Number(declared) !== expected)) throw new Failure(400, 'Incorrect chunk length')
	const bytes = await req.read(limits.chunk)
	if (bytes.byteLength !== expected) throw new Failure(400, 'Incorrect chunk length')
	// Body reads may outlive a revocation, expiry or permission change.
	await reload(req, res, row)
	await active(row)
	const path = file(row.id, offset / limits.chunk)
	if (retry) {
		if (stat(path).size !== bytes.byteLength || sha256Hex(readBytes(path, 0, bytes.byteLength)) !== sha256Hex(bytes)) throw conflict()
		return metadata(row)
	}
	try {
		const free = statfs(directory()).freeBytes
		if (!Number.isSafeInteger(free) || free < limits.reserve + bytes.byteLength) throw new Failure(507, 'Insufficient upload storage')
		writeBytesCreate(path, bytes)
		const updated = await db().updateTable('uploads').set({ offset: row.offset + bytes.byteLength }).where('id', '=', row.id).where('offset', '=', row.offset).where('state', '=', 'receiving').executeTakeFirstOrThrow()
		if (updated.numUpdatedRows !== 1n) throw conflict()
	} catch (error) {
		// Reconcile against committed metadata before trusting a possibly written tail.
		recovered = false
		throw error
	}
	return metadata({ ...row, offset: row.offset + bytes.byteLength })
}, true)

/** Verifies all stored bytes and records ready; it never imports or runs them. */
export const complete = (req: Request) => access(req, async row => {
	if (row.state === 'ready') return metadata(row)
	if (row.offset !== row.size) throw conflict()
	let digest: string
	try { digest = sha256Files(files(row)) }
	catch (error) { recovered = false; throw error }
	if (digest !== row.sha256) {
		await discard(row)
		throw new Failure(422, 'Upload digest does not match')
	}
	await active(row)
	const updated = await db().updateTable('uploads').set({ state: 'ready' }).where('id', '=', row.id).where('offset', '=', row.size).where('state', '=', 'receiving').executeTakeFirstOrThrow()
	if (updated.numUpdatedRows !== 1n) throw conflict()
	return metadata({ ...row, state: 'ready' })
}, true)

/** Removes an owned upload and releases its reservation only after cleanup. */
export const cancel = (req: Request) => access(req, async row => { await discard(row) }, true)


/** Holds the source exclusively through durable intent creation and FIFO dispatch. */
export const handoff = (req: Request, submit: (row: Upload) => Promise<Deployment>) => access(req, async row => {
	if (row.state !== 'ready' || row.offset !== row.size) throw new Failure(409, 'Upload must be ready before deployment')
	return submit(row)
}, true)
