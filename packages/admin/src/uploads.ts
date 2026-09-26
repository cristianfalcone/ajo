import * as auth from 'ajo-kit-auth'
import { Failure, type Request, type Response } from 'ajo-kit'
import { number, object, parse, pipe, string, transform } from 'ajo-kit/validate'
import { randomBase64Url, sha256Hex } from 'ajo-kit/platform'
import { listDirectory, makeDirectory, readBytes, removeFile, sha256Files, stat, statfs, writeBytesCreate } from 'ajo-admin-host'
import { db, type Deployment, type Upload } from './data'
import { DATA } from './files'
import { APP, TARGET, baseOf } from './group'
import { join } from './path'
import { pending, reconcile } from './receipts'

/** Receiver bounds apply to retained files, including completed uploads. */
export const limits = { chunk: 512 * 1024, size: 128 * 1024 * 1024, account: 1, total: 4, lifetime: 15 * 60 * 1000, reserve: 64 * 1024 * 1024 } as const
const ID = /^[a-f0-9]{32}$/
const FILE = /^([a-f0-9]{32})-(0|[1-9][0-9]*)$/
const columns = ['id', 'user', 'token', 'target', 'size', 'sha256', 'offset', 'state', 'created', 'expiry'] as const
const directory = () => join(DATA, 'uploads')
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
	if (!req.token || typeof req.token.subject !== 'string' || !req.token.subject.startsWith('app:') || !APP.test(req.token.subject.slice(4))) {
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

// A single admin instance owns this spool. Refuse competing maintenance/admission instead of
// accumulating waiting requests; active bounded body readers keep their files. Full recovery runs
// after start and after any storage failure; every reservation also sweeps expired and deleting rows.
const maintain = async () => {
	if (cleaning || admitting) throw unavailable()
	cleaning = true
	// Keep sources protected even when their active request finishes during cleanup.
	const protectedIds = new Set(busy)
	try {
		if (!recovered) {
			try { makeDirectory(directory()) }
			catch (error) {
				if (stat(directory()).type !== 'directory') throw error
			}
		}
		const rows = await db().selectFrom('uploads').select(columns).execute()
		await reconcile()
		for (const row of await db().selectFrom('deployments').select('id').where('state', 'in', pending).execute()) protectedIds.add(row.id)
		if (!recovered) {
			for (const name of leaves()) {
				const match = FILE.exec(name)!
				if (protectedIds.has(match[1])) continue
				const row = rows.find(row => row.id === match[1])
				if (!row || Number(match[2]) >= Math.ceil(row.offset / limits.chunk)) removeFile(join(directory(), name))
			}
		}
		for (const row of rows) {
			if (protectedIds.has(row.id)) continue
			if (row.state === 'deleting' || row.expiry <= Date.now() || (!recovered && !intact(row))) await discard(row)
		}
		recovered = true
	} catch {
		recovered = false
		throw unavailable()
	} finally {
		cleaning = false
	}
}

const intact = (row: Upload) => {
	try { return files(row).every(item => { const info = stat(item.path); return info.type === 'file' && info.size === item.size }) }
	catch { return false }
}

const active = async (row: Upload) => {
	if (row.expiry <= Date.now()) {
		await discard(row)
		throw new Failure(410, 'Upload expired')
	}
	if (row.state === 'deleting') throw new Failure(410, 'Upload is being removed')
}

// Validate the id before it becomes the lock key; one owner check runs under the lock before any work.
const access = async <T>(req: Request, work: (row: Upload) => Promise<T>) => {
	const { user, token } = bearer(req)
	const id = req.params.id ?? ''
	if (!ID.test(id)) throw missing()
	if (!recovered) await maintain()
	if (cleaning) throw unavailable()
	if (busy.has(id)) throw conflict()
	busy.add(id)
	try {
		const row = await db().selectFrom('uploads').select(columns).where('id', '=', id).where('user', '=', user).where('token', '=', token).executeTakeFirst()
		if (!row) throw missing()
		await auth.admit(req, `app:${baseOf(row.target)}`, 'apps:deploy')
		if (await pinned(id)) throw new Failure(409, 'Upload is pinned by a pending deployment')
		await active(row)
		return await work(row)
	} finally { busy.delete(id) }
}

const invalid = () => new Failure(400, 'Invalid upload metadata')
const matching = (pattern: RegExp) => pipe(string(), transform(value => {
	if (!pattern.test(value)) throw invalid()
	return value
}))
const Metadata = object({
	target: matching(TARGET),
	size: pipe(number(), transform(value => {
		if (!Number.isSafeInteger(value) || value < 1) throw invalid()
		if (value > limits.size) throw new Failure(413, 'Upload exceeds the artifact limit')
		return value
	})),
	sha256: matching(/^[a-f0-9]{64}$/),
})

/** Reserves space for one immutable upload, never a deployment. */
export const create = async (req: Request) => {
	const identity = bearer(req)
	const { target, size, sha256 } = parse(Metadata, req.body)
	await auth.admit(req, `app:${baseOf(target)}`, 'apps:deploy')
	await maintain()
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
})

/** Removes an owned upload and releases its reservation only after cleanup. */
export const cancel = (req: Request) => access(req, async row => { await discard(row) })

/** Holds the source exclusively through durable intent creation and FIFO dispatch; `verify` hashes every stored byte once the caller's cheap refusals pass. */
export const handoff = (req: Request, submit: (row: Upload, verify: () => Promise<void>) => Promise<Deployment>) => access(req, async row => {
	if (row.offset !== row.size) throw new Failure(409, 'Upload is incomplete')
	return submit(row, async () => {
		let digest: string
		try { digest = sha256Files(files(row)) }
		catch (error) { recovered = false; throw error }
		if (digest !== row.sha256) {
			await discard(row)
			throw new Failure(422, 'Upload digest does not match; nothing was submitted')
		}
	})
})
