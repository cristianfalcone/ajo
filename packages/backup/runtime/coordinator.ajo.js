import app from 'runtime:app'
import {
	ageEncryptFile,
	createHash,
	generateKeyPair,
	randomUUID,
	sha256,
	sign,
	verify,
} from 'runtime:crypto'
import {
	applyPages,
	diffPages,
	listDirectory,
	makeDirectory,
	readBytes,
	removeFile,
	sha256File,
	stat,
	watchDirectory,
	writeAtomic,
	writeBytesCreate,
} from 'runtime:fs'
import open, { backup } from 'runtime:sqlite'
import { base64Encode, encodeDescriptor, verifyDescriptor } from './descriptor.js'
import { protectedThrough } from './drive.js'
import { createRemote, ReauthorizationRequired } from './remote.js'
import { encodeRemote, offHostState, parseConnection, parseRemote, retire } from './uploader.js'
import {
	decodeFileName,
	encodeFileName,
	glanceChanged,
	isAgeRecipient,
	isAppName,
	isGeneration,
	isHash,
	isSqliteFile,
	MAXIMUM_UNITS,
	planGeneration,
	planSource,
	planUnit,
	projectionReason,
	sampleClock,
	sequenceName,
	shouldCapture,
	shouldRotate,
	takeRecoveryBreak,
} from './logic.js'

const DATA_ROOT = '/ajo/data'
const PRIVATE_ROOT = '/ajo/bkp'
const SPOOL_ROOT = `${PRIVATE_ROOT}/spool`
const STATE_ROOT = '/ajo/state/bkp'
const PROJECTION_PATH = `${STATE_ROOT}/last.tsv`
const PUBLIC_KEY_PATH = `${PRIVATE_ROOT}/writer-public.ed25519`
const PRIVATE_SEED_PATH = `${PRIVATE_ROOT}/writer-seed.ed25519`
const CONNECTION_PATH = `${PRIVATE_ROOT}/drive.tsv`
const REMOTE_ROOT = `${PRIVATE_ROOT}/remote`
const WATCH_DEBOUNCE_MS = 250
const textEncoder = new TextEncoder()
const textDecoder = new TextDecoder()

const fail = reason => { throw new Error(reason) }
const message = error => error instanceof Error ? error.message : String(error ?? 'failed')

const parseSeconds = (name, fallback, maximum) => {
	const configured = app.env(name)
	const value = configured === undefined ? fallback : configured
	if (typeof value !== 'string' || !/^[1-9][0-9]*$/.test(value) ||
		!Number.isSafeInteger(Number(value)) || Number(value) > maximum) {
		fail(`${name} must be an integer from 1 through ${maximum}`)
	}
	return Number(value)
}

const configure = () => {
	if (app.data !== DATA_ROOT) fail(`AJO_DATA must be ${DATA_ROOT}`)
	if (app.argv.length) fail('the backup coordinator does not accept arguments')
	const recipient = app.env('AJO_BKP_RECIPIENT')
	if (!isAgeRecipient(recipient)) fail('AJO_BKP_RECIPIENT must be a canonical age X25519 recipient')
	return {
		recipient,
		recipientId: hex(sha256(textEncoder.encode(recipient))),
		cadenceSeconds: parseSeconds('AJO_BKP_CADENCE_SECONDS', '15', 3600),
		generationSeconds: parseSeconds('AJO_BKP_GENERATION_SECONDS', '86400', 86400),
		// Retention is armed only by an explicit count; without it the
		// coordinator never deletes anything, local or remote.
		retainGenerations: app.env('AJO_BKP_RETAIN_GENERATIONS') === undefined
			? undefined
			: parseSeconds('AJO_BKP_RETAIN_GENERATIONS', '0', 365),
		testOrigin: app.env('AJO_BKP_TEST_DRIVE_ORIGIN'),
	}
}

const details = path => {
	try { return stat(path) } catch { return undefined }
}

const requireDirectory = (path, label) => {
	const found = details(path)
	if (!found || found.type !== 'directory') fail(`${label} must be an existing directory`)
}

const ensureDirectory = path => {
	const found = details(path)
	if (found) {
		if (found.type !== 'directory') fail(`required directory is not a directory: ${path}`)
		return
	}
	makeDirectory(path)
}

const removeRegular = path => {
	const found = details(path)
	if (!found) return false
	if (found.type !== 'file') fail(`refusing to remove non-file spool entry: ${path}`)
	removeFile(path)
	return true
}

const probeDirectory = path => {
	const probe = `${path}/.coordinator-probe-${randomUUID()}.tmp`
	writeBytesCreate(probe, new Uint8Array([0]))
	removeFile(probe)
}

const hex = bytes => [...bytes].map(value => value.toString(16).padStart(2, '0')).join('')

const readExact = (path, expected, label) => {
	const found = details(path)
	if (!found || found.type !== 'file' || found.size !== expected) {
		fail(`${label} must be a ${expected}-byte regular file`)
	}
	const value = readBytes(path, 0, expected)
	if (!(value instanceof Uint8Array) || value.length !== expected) fail(`${label} could not be read exactly`)
	return value
}

const loadWriter = () => {
	const publicFound = details(PUBLIC_KEY_PATH)
	const privateFound = details(PRIVATE_SEED_PATH)
	if (publicFound && !privateFound) {
		if (listDirectory(SPOOL_ROOT).length) fail('writer private seed is missing while the backup spool is not empty')
		removeRegular(PUBLIC_KEY_PATH)
	}
	if (!publicFound && privateFound) fail('writer public key is missing while its private seed exists')
	if (!details(PRIVATE_SEED_PATH)) {
		if (listDirectory(SPOOL_ROOT).length) fail('writer keypair is missing while the backup spool is not empty')
		const pair = generateKeyPair()
		try {
			writeBytesCreate(PUBLIC_KEY_PATH, pair.publicKey.x)
			writeBytesCreate(PRIVATE_SEED_PATH, pair.privateKey.d)
		} catch (error) {
			if (!details(PRIVATE_SEED_PATH)) removeRegular(PUBLIC_KEY_PATH)
			throw error
		}
	}
	const publicBytes = readExact(PUBLIC_KEY_PATH, 32, 'writer public key')
	const privateBytes = readExact(PRIVATE_SEED_PATH, 32, 'writer private seed')
	const publicKey = { kty: 'OKP', crv: 'Ed25519', x: publicBytes }
	const privateKey = { ...publicKey, d: privateBytes }
	const trial = textEncoder.encode('ajo.bkp.writer/v1')
	if (!verify(publicKey, trial, sign(privateKey, trial))) fail('writer keypair does not match')
	return {
		publicKey,
		privateKey,
		publicBytes,
		keyId: hex(sha256(publicBytes)),
	}
}

const initialize = () => {
	requireDirectory(DATA_ROOT, 'AJO_DATA')
	requireDirectory(PRIVATE_ROOT, 'backup private root')
	requireDirectory(STATE_ROOT, 'backup state root')
	ensureDirectory(SPOOL_ROOT)
	probeDirectory(SPOOL_ROOT)
	probeDirectory(PRIVATE_ROOT)
}

const sourceIdentity = (appName, file) => hex(sha256(textEncoder.encode(`${appName}\0${file}`)))

const sourceState = (appName, file) => ({
	id: sourceIdentity(appName, file),
	app: appName,
	file,
	encodedFile: encodeFileName(file),
	path: `${DATA_ROOT}/${appName}/${file}`,
	present: false,
	generation: undefined,
	generationRoot: undefined,
	startedMs: 0,
	sequence: -1,
	units: 0,
	lastCaptureMs: 0,
	pending: 0,
	headPath: undefined,
	resultHash: undefined,
	recipientId: undefined,
	glance: undefined,
	dataVersion: undefined,
	observer: undefined,
	failure: '',
	discoveryFailure: '',
	recoveryReason: '',
	recoveryBlocked: false,
	forceGeneration: false,
	reusableGenerations: [],
	planned: undefined,
	remoteVerified: 0,
	protectedMs: 0,
	remoteFailure: '',
	remoteUnits: new Map(),
})

const descriptorPattern = /^(\d{20})\.unit\.tsv$/
const payloadPattern = /^(\d{20})\.(base|delta)\.age$/
const headPattern = /^head-(\d{20})\.sqlite$/
const temporaryPattern = /^(\d{20})\.(delta|proof)\.tmp$/

const unitSequence = name => {
	for (const pattern of [descriptorPattern, payloadPattern, headPattern, temporaryPattern]) {
		const matched = pattern.exec(name)
		if (matched) return Number(matched[1])
	}
	return undefined
}

class RecoveryIntegrityError extends Error {}

const integrityFail = reason => { throw new RecoveryIntegrityError(reason) }

const truncateGeneration = (root, from, names) => {
	for (const name of names) {
		const sequence = unitSequence(name)
		if (sequence !== undefined && sequence >= from) removeRegular(`${root}/${name}`)
	}
}

const readRecoveryDescriptor = path => {
	const found = stat(path)
	if (found.type !== 'file' || found.size <= 0 || found.size > 16384) {
		integrityFail('descriptor is not a bounded regular file')
	}
	const bytes = readBytes(path, 0, found.size)
	if (!(bytes instanceof Uint8Array) || bytes.length !== found.size) {
		fail('descriptor recovery read was incomplete')
	}
	for (const byte of bytes) {
		if (byte !== 9 && byte !== 10 && (byte < 32 || byte > 126)) {
			integrityFail('descriptor contains non-ASCII bytes')
		}
	}
	return textDecoder.decode(bytes)
}

const recoverGeneration = (sourceId, generation, root, writer) => {
	let degraded = false
	let breakAt
	const descriptorNames = []
	const names = listDirectory(root)
	const entries = new Set(names)
	for (const name of names) {
		const path = `${root}/${name}`
		if (temporaryPattern.test(name)) {
			const found = stat(path)
			if (found.type !== 'file') integrityFail(`temporary spool entry is not a regular file: ${path}`)
			removeFile(path)
			continue
		}
		if (descriptorPattern.test(name)) descriptorNames.push(name)
		else if (!payloadPattern.test(name) && !headPattern.test(name)) degraded = true
	}
	const records = []
	for (let index = 0; index < descriptorNames.length; index++) {
		const expected = `${sequenceName(index)}.unit.tsv`
		if (descriptorNames[index] !== expected) {
			breakAt = index
			break
		}
		try {
			const descriptor = readRecoveryDescriptor(`${root}/${expected}`)
			let record
			try {
				record = verifyDescriptor(descriptor,
					(data, signature) => verify(writer.publicKey, data, signature))
			} catch (error) {
				integrityFail(message(error))
			}
			if (record.generation !== generation || record.writer_key_id !== writer.keyId ||
				sourceIdentity(record.app, decodeFileName(record.file)) !== sourceId ||
				Number(record.sequence) !== index || (index > 0 && (
					record.app !== records[index - 1].app || record.file !== records[index - 1].file ||
					record.age_recipient_fingerprint !== records[index - 1].age_recipient_fingerprint ||
					record.parent_plaintext_sha256 !== records[index - 1].result_image_sha256))) {
				integrityFail('descriptor chain identity is inconsistent')
			}
			const unit = planUnit(root, index, record.kind)
			if (!entries.has(unit.payload.slice(root.length + 1))) {
				integrityFail('unit payload is missing for its descriptor')
			}
			const payload = stat(unit.payload)
			if (payload.type !== 'file' || payload.size !== Number(record.ciphertext_bytes)) {
				integrityFail('unit payload shape does not match its descriptor')
			}
			if (sha256File(unit.payload) !== record.ciphertext_sha256) {
				integrityFail('unit payload hash does not match its descriptor')
			}
			records.push(record)
		} catch (error) {
			if (error instanceof RecoveryIntegrityError) {
				breakAt = index
				break
			}
			throw error
		}
	}
	if (breakAt !== undefined) {
		truncateGeneration(root, breakAt, names)
		degraded = true
	}
	const publishedPayloads = new Set(records.map((record, index) =>
		`${sequenceName(index)}.${record.kind}.age`))
	for (const name of listDirectory(root)) {
		if (payloadPattern.test(name) && !publishedPayloads.has(name)) {
			const path = `${root}/${name}`
			const found = stat(path)
			if (found.type !== 'file') integrityFail(`orphan payload is not a regular file: ${path}`)
			removeFile(path)
		}
	}
	let headPath
	if (records.length) {
		const last = records[records.length - 1]
		headPath = planUnit(root, records.length - 1, last.kind).candidate
		const headName = headPath.slice(root.length + 1)
		if (!entries.has(headName)) {
			headPath = undefined
			degraded = true
		} else {
			const found = stat(headPath)
			if (found.type !== 'file' || sha256File(headPath) !== last.result_image_sha256) {
				headPath = undefined
				degraded = true
			}
		}
	}
	for (const name of listDirectory(root)) {
		if (headPattern.test(name) && `${root}/${name}` !== headPath) {
			const path = `${root}/${name}`
			const found = stat(path)
			if (found.type !== 'file') integrityFail(`sealed head is not a regular file: ${path}`)
			removeFile(path)
		}
	}
	const empty = records.length === 0 && listDirectory(root).length === 0
	return { records, headPath, degraded, empty }
}

const recover = writer => {
	const recovered = new Map()
	const broken = new Set()
	const blocked = new Set()
	const reusable = new Map()
	let degraded = false
	let failed = false
	for (const sourceId of listDirectory(SPOOL_ROOT)) {
		const sourceRoot = `${SPOOL_ROOT}/${sourceId}`
		let sourceDetails
		try { sourceDetails = stat(sourceRoot) } catch (error) {
			if (isHash(sourceId)) {
				failed = true
				blocked.add(sourceId)
				console.error(`[ajo] [error] backup_recovery\trecovery_failure\t${sourceId}\t-\t${message(error)}`)
			} else {
				degraded = true
			}
			continue
		}
		if (/^\.coordinator-probe-[0-9a-f-]+\.tmp$/.test(sourceId) &&
			sourceDetails.type === 'file') {
			removeRegular(sourceRoot)
			continue
		}
		if (!isHash(sourceId) || sourceDetails.type !== 'directory') {
			degraded = true
			if (isHash(sourceId)) blocked.add(sourceId)
			continue
		}
		let pending = 0
		let current
		try {
			for (const generation of listDirectory(sourceRoot)) {
				const generationRoot = `${sourceRoot}/${generation}`
				try {
					if (!isGeneration(generation)) integrityFail('spool generation name is invalid')
					const generationDetails = stat(generationRoot)
					if (generationDetails.type !== 'directory') integrityFail('spool generation is not a directory')
					const outcome = recoverGeneration(sourceId, generation, generationRoot, writer)
					pending += outcome.records.length
					if (outcome.empty) {
						const entries = reusable.get(sourceId) ?? []
						entries.push({ generation, root: generationRoot })
						reusable.set(sourceId, entries)
					}
					if (outcome.degraded) {
						degraded = true
						broken.add(sourceId)
						console.error(`[ajo] [warning] backup_recovery\trecovery_integrity_failure\t${sourceId}\t${generation}`)
					}
					if (!outcome.records.length) continue
					const first = outcome.records[0]
					const last = outcome.records[outcome.records.length - 1]
					const candidate = {
						app: first.app,
						file: decodeFileName(first.file),
						generation,
						generationRoot,
						startedMs: Number(first.source_time_lower_bound_ms),
						sequence: outcome.records.length - 1,
						units: outcome.records.length,
						lastCaptureMs: Number(last.source_time_lower_bound_ms),
						headPath: outcome.headPath,
						resultHash: last.result_image_sha256,
						recipientId: last.age_recipient_fingerprint,
					}
					if (!current || candidate.lastCaptureMs > current.lastCaptureMs ||
						(candidate.lastCaptureMs === current.lastCaptureMs && candidate.generation > current.generation)) current = candidate
				} catch (error) {
					if (error instanceof RecoveryIntegrityError) {
						degraded = true
						broken.add(sourceId)
						console.error(`[ajo] [warning] backup_recovery\trecovery_integrity_failure\t${sourceId}\t${generation}\t${message(error)}`)
					} else {
						failed = true
						blocked.add(sourceId)
						console.error(`[ajo] [error] backup_recovery\trecovery_failure\t${sourceId}\t${generation}\t${message(error)}`)
					}
				}
			}
		} catch (error) {
			failed = true
			blocked.add(sourceId)
			console.error(`[ajo] [error] backup_recovery\trecovery_failure\t${sourceId}\t-\t${message(error)}`)
		}
		if (current) {
			const state = sourceState(current.app, current.file)
			const reusableGenerations = reusable.get(sourceId) ?? []
			Object.assign(state, current, {
				pending,
				reusableGenerations,
				forceGeneration: reusableGenerations.length > 0,
			})
			recovered.set(sourceId, state)
		}
	}
	for (const sourceId of broken) {
		const state = recovered.get(sourceId)
		if (state) Object.assign(state, { forceGeneration: true, recoveryReason: 'recovery_integrity_failure' })
	}
	for (const sourceId of blocked) {
		const state = recovered.get(sourceId)
		if (state) Object.assign(state, { recoveryBlocked: true, failure: 'recovery_failure' })
	}
	return { sources: recovered, broken, blocked, reusable, degraded, failed }
}

const inspectDatabase = path => {
	const database = open(path, { readonly: true, create: false })
	try {
		const integrity = database.prepare('PRAGMA integrity_check').all()
		if (integrity.length !== 1 || integrity[0].integrity_check !== 'ok') fail('integrity_check failed')
		if (database.prepare('PRAGMA foreign_key_check').all().length) fail('foreign_key_check failed')
		if (database.prepare('PRAGMA journal_mode').get().journal_mode !== 'delete') fail('sealed image is not in delete journal mode')
	} finally {
		database.close()
	}
}

const glance = path => {
	const database = details(path)
	if (!database || database.type !== 'file') fail('database source is not a regular file')
	const wal = details(`${path}-wal`)
	if (wal && wal.type !== 'file') fail('database WAL is not a regular file')
	return {
		database: { size: database.size, mtime: database.mtime },
		wal: wal ? { size: wal.size, mtime: wal.mtime } : null,
	}
}

const closeObserver = state => {
	if (!state.observer) return
	try { state.observer.close() } catch {}
	state.observer = undefined
	state.dataVersion = undefined
}

const sampleDataVersion = state => {
	try {
		if (!state.observer) state.observer = open(state.path, { readonly: true, create: false })
		const row = state.observer.prepare('PRAGMA data_version').get()
		if (!row || !Number.isSafeInteger(row.data_version) || row.data_version < 0) {
			fail('PRAGMA data_version returned an invalid value')
		}
		return row.data_version
	} catch {
		closeObserver(state)
		return undefined
	}
}

const createGeneration = state => {
	if (state.planned) return state.planned
	while (state.reusableGenerations.length) {
		const reusable = state.reusableGenerations.shift()
		if (listDirectory(reusable.root).length) continue
		state.planned = reusable
		return state.planned
	}
	const sourceRoot = planSource(SPOOL_ROOT, state.id)
	ensureDirectory(sourceRoot)
	for (let attempt = 0; attempt < 16; attempt++) {
		const generation = randomUUID().replaceAll('-', '')
		const root = planGeneration(sourceRoot, generation)
		if (details(root)) continue
		makeDirectory(root)
		state.planned = { generation, root }
		return state.planned
	}
	fail('could not allocate a unique generation directory')
}

const cleanupAttempt = paths => {
	for (const path of paths) removeRegular(path)
}

const capture = (state, currentGlance, currentDataVersion, context) => {
	const nowMs = Math.floor(Date.now())
	const rotate = state.forceGeneration || !state.generation || shouldRotate({
		nowMs,
		startedMs: state.startedMs,
		units: state.units,
		generationSeconds: context.config.generationSeconds,
		maximumUnits: MAXIMUM_UNITS,
	})
	const next = rotate ? 0 : state.sequence + 1
	const generation = rotate ? createGeneration(state) : {
		generation: state.generation,
		root: state.generationRoot,
	}
	const kind = next === 0 ? 'base' : 'delta'
	const paths = planUnit(generation.root, next, kind)
	let clock
	let published = false
	let live
	try {
		live = open(state.path, { readonly: true, create: false })
		live.exec('BEGIN')
		try {
			clock = sampleClock(context.clock, Date.now(), performance.now())
			if (state.lastCaptureMs && clock.sample.lowerBoundMs < state.lastCaptureMs) {
				clock = {
					healthy: false,
					sample: { ...clock.sample, lowerBoundMs: state.lastCaptureMs },
				}
			}
			context.clock = clock.sample
			const materialized = live.prepare('PRAGMA schema_version').get()
			if (!materialized || !Number.isSafeInteger(materialized.schema_version)) fail('snapshot materialization failed')
			backup(live, paths.candidate)
			live.exec('COMMIT')
		} catch (error) {
			try { live.exec('ROLLBACK') } catch {}
			throw error
		}
		live.close()
		live = undefined
		inspectDatabase(paths.candidate)
		const resultHash = sha256File(paths.candidate)
		let plaintextPath = paths.candidate
		let format = 'sqlite/v3'
		if (kind === 'delta') {
			if (!state.headPath || !state.resultHash || sha256File(state.headPath) !== state.resultHash) {
				fail('sealed parent does not match the prior descriptor')
			}
			const delta = diffPages(state.headPath, paths.candidate, paths.delta)
			if (delta.changedPages === 0) {
				cleanupAttempt([paths.delta, paths.candidate])
				state.glance = currentGlance
				state.dataVersion = currentDataVersion
				state.failure = clock.healthy ? '' : 'clock_discontinuity'
				return { emitted: false, clockHealthy: clock.healthy }
			}
			applyPages(state.headPath, paths.delta, paths.proof)
			if (sha256File(paths.proof) !== resultHash) fail('delta reconstruction hash does not match the candidate')
			inspectDatabase(paths.proof)
			removeRegular(paths.proof)
			plaintextPath = paths.delta
			format = 'ajo.pages/v1'
		}
		const plaintext = details(plaintextPath)
		if (!plaintext || plaintext.type !== 'file' || plaintext.size <= 0) fail('plaintext unit is not a non-empty regular file')
		const plaintextHash = sha256File(plaintextPath)
		ageEncryptFile(context.config.recipient, plaintextPath, paths.payload)
		if (sha256File(plaintextPath) !== plaintextHash) fail('plaintext unit changed while it was encrypted')
		const ciphertext = details(paths.payload)
		if (!ciphertext || ciphertext.type !== 'file' || ciphertext.size <= 0) fail('ciphertext unit is not a non-empty regular file')
		const descriptor = encodeDescriptor({
			schema: 'ajo.bkp.unit/v1',
			app: state.app,
			file: state.encodedFile,
			generation: generation.generation,
			sequence: String(next),
			kind,
			source_time_lower_bound_ms: String(clock.sample.lowerBoundMs),
			source_monotonic_ms: String(clock.sample.monotonicMs),
			plaintext_sha256: plaintextHash,
			plaintext_bytes: String(plaintext.size),
			ciphertext_sha256: sha256File(paths.payload),
			ciphertext_bytes: String(ciphertext.size),
			parent_plaintext_sha256: kind === 'base' ? '-' : state.resultHash,
			result_image_sha256: resultHash,
			unit_format: format,
			encryption_format: 'age/v1-x25519',
			age_recipient_fingerprint: context.config.recipientId,
			producer: 'ajo-backup/1',
			writer_key_id: context.writer.keyId,
		}, data => sign(context.writer.privateKey, data))
		writeBytesCreate(paths.descriptor, textEncoder.encode(descriptor))
		published = true
		const priorHead = state.headPath
		Object.assign(state, {
			generation: generation.generation,
			generationRoot: generation.root,
			startedMs: kind === 'base' ? clock.sample.lowerBoundMs : state.startedMs,
			sequence: next,
			units: kind === 'base' ? 1 : state.units + 1,
			lastCaptureMs: clock.sample.lowerBoundMs,
			pending: state.pending + 1,
			headPath: paths.candidate,
			resultHash,
			recipientId: context.config.recipientId,
			glance: currentGlance,
			dataVersion: currentDataVersion,
			failure: clock.healthy ? '' : 'clock_discontinuity',
			forceGeneration: state.reusableGenerations.length > 0,
			planned: undefined,
		})
		if (kind === 'delta') {
			removeRegular(paths.delta)
			if (priorHead !== paths.candidate) removeRegular(priorHead)
		}
		if (context.remote && context.remote.scanned.has(state.id)) {
			const units = state.remoteUnits.get(generation.generation) ?? []
			units[next] = { capturedMs: clock.sample.lowerBoundMs, verified: false }
			state.remoteUnits.set(generation.generation, units)
			context.remote.queue.push({
				state,
				sourceId: state.id,
				generation: generation.generation,
				generationRoot: generation.root,
				sequence: next,
				kind,
				capturedMs: clock.sample.lowerBoundMs,
			})
		}
		return { emitted: true, clockHealthy: clock.healthy }
	} catch (error) {
		if (live) {
			try { live.close() } catch {}
		}
		if (!published) cleanupAttempt([paths.proof, paths.delta, paths.candidate, paths.payload])
		throw error
	}
}

const remoteRequest = async ({ url, method, headers, body, maxBody }) => {
	const response = await fetch(url, { method, headers, body, maxBody, redirect: 'manual' })
	return {
		status: response.status,
		header: name => response.headers.get(name) ?? undefined,
		body: async () => new Uint8Array(await response.arrayBuffer()),
	}
}

const remoteDigest = () => {
	const hasher = createHash('sha256')
	return {
		update: bytes => hasher.update(bytes),
		hex: () => hex(hasher.digest()),
	}
}

const loadConnection = () => {
	const found = details(CONNECTION_PATH)
	if (!found) return undefined
	if (found.type !== 'file' || found.size <= 0 || found.size > 16384) {
		fail('drive connection record is not a bounded regular file')
	}
	return parseConnection(textDecoder.decode(readBytes(CONNECTION_PATH, 0, found.size)))
}

const createRemoteContext = config => {
	const connection = loadConnection()
	if (!connection) return undefined
	return {
		connection,
		driver: createRemote({
			request: remoteRequest,
			now: () => performance.now(),
			sleep: ms => new Promise(resolve => setTimeout(resolve, ms)),
			random: () => Math.random(),
			testOrigin: config.testOrigin,
		}),
		access: undefined,
		accessExpiresMs: 0,
		reauth: false,
		busy: false,
		scanned: new Set(),
		queue: [],
		gcAfterMs: 0,
	}
}

const remoteToken = async context => {
	const remote = context.remote
	if (remote.access && Date.now() < remote.accessExpiresMs - 30000) return remote.access
	const { clientId, clientSecret, refreshToken } = remote.connection
	const result = await remote.driver.refresh({ clientId, clientSecret, refreshToken })
	remote.access = result.accessToken
	remote.accessExpiresMs = Date.now() + result.expiresInSeconds * 1000
	return remote.access
}

const descriptorFields = path => {
	const found = stat(path)
	if (found.type !== 'file' || found.size <= 0 || found.size > 16384) {
		fail('unit descriptor is not a bounded regular file')
	}
	const text = textDecoder.decode(readBytes(path, 0, found.size))
	const fields = new Map()
	for (const line of text.split('\n')) {
		const separator = line.indexOf('\t')
		if (separator > 0) fields.set(line.slice(0, separator), line.slice(separator + 1))
	}
	return fields
}

const ledgerPath = (sourceId, generation, sequence) =>
	`${REMOTE_ROOT}/${sourceId}/${generation}/${sequenceName(sequence)}.tsv`

const readLedger = path => {
	const found = details(path)
	if (!found) return undefined
	if (found.type !== 'file' || found.size <= 0 || found.size > 16384) {
		fail(`remote ledger is not a bounded regular file: ${path}`)
	}
	return parseRemote(textDecoder.decode(readBytes(path, 0, found.size)))
}

const protectedForSource = state => {
	let best = 0
	for (const units of state.remoteUnits.values()) {
		best = Math.max(best, protectedThrough(units.map(unit => ({
			payloadVerified: unit.verified,
			descriptorVerified: unit.verified,
			capturedAtMs: unit.capturedMs,
		})), 0))
	}
	return best
}

/**
 * Rebuild one source's remote picture from the spool and its ledgers, and
 * enqueue every sealed unit that is not verified off-host yet. Runs once
 * per source; later captures enqueue themselves.
 */
const remoteScan = (context, state, sourceId) => {
	state.remoteUnits = new Map()
	state.remoteVerified = 0
	const sourceRoot = `${SPOOL_ROOT}/${sourceId}`
	if (!details(sourceRoot)) return
	let pending = 0
	for (const generation of listDirectory(sourceRoot).sort()) {
		if (!isGeneration(generation)) continue
		const generationRoot = `${sourceRoot}/${generation}`
		const units = []
		for (let sequence = 0; ; sequence++) {
			const name = `${sequenceName(sequence)}.unit.tsv`
			const descriptorPath = `${generationRoot}/${name}`
			if (!details(descriptorPath)) break
			const fields = descriptorFields(descriptorPath)
			const capturedMs = Number(fields.get('source_time_lower_bound_ms'))
			const kind = fields.get('kind')
			if (!Number.isSafeInteger(capturedMs) || (kind !== 'base' && kind !== 'delta')) {
				fail('unit descriptor timing or kind is invalid')
			}
			const ledger = readLedger(ledgerPath(sourceId, generation, sequence))
			const verified = ledger?.verified === true
			units.push({ capturedMs: ledger?.capturedMs ?? capturedMs, verified })
			if (verified) {
				state.remoteVerified += 1
			} else {
				pending += 1
				context.remote.queue.push({
					state,
					sourceId,
					generation,
					generationRoot,
					sequence,
					kind,
					capturedMs,
				})
			}
		}
		if (units.length) state.remoteUnits.set(generation, units)
	}
	state.pending = pending
	state.protectedMs = protectedForSource(state)
}

const uploadUnit = async (context, entry) => {
	const remote = context.remote
	const paths = planUnit(entry.generationRoot, entry.sequence, entry.kind)
	const payload = details(paths.payload)
	const descriptor = details(paths.descriptor)
	// Tamper recovery truncates chains between pumps: a queued unit whose
	// spool pair vanished is finished work, not a failure.
	if (!payload || !descriptor) return false
	const fields = descriptorFields(paths.descriptor)
	const ciphertextHash = fields.get('ciphertext_sha256')
	const ciphertextBytes = Number(fields.get('ciphertext_bytes'))
	if (!isHash(ciphertextHash) || !Number.isSafeInteger(ciphertextBytes) ||
		ciphertextBytes !== payload.size) {
		fail('queued unit descriptor does not match its payload')
	}
	const token = () => remoteToken(context)
	const path = ledgerPath(entry.sourceId, entry.generation, entry.sequence)
	let ledger = readLedger(path)
	if (ledger?.verified) return true
	if (!ledger) {
		const payloadId = (await remote.driver.generateId(await token())).fileId
		const descriptorId = (await remote.driver.generateId(await token())).fileId
		ensureDirectory(REMOTE_ROOT)
		ensureDirectory(`${REMOTE_ROOT}/${entry.sourceId}`)
		ensureDirectory(`${REMOTE_ROOT}/${entry.sourceId}/${entry.generation}`)
		ledger = {
			source: entry.sourceId,
			generation: entry.generation,
			sequence: entry.sequence,
			capturedMs: entry.capturedMs,
			payloadFileId: payloadId,
			descriptorFileId: descriptorId,
			verified: false,
		}
		writeAtomic(path, encodeRemote(ledger))
	}
	const parent = remote.connection.rootId
	const prefix = `${entry.sourceId}-${entry.generation}-${sequenceName(entry.sequence)}`
	const properties = {
		ajo_schema: 'ajo.bkp/v1',
		ajo_source: entry.sourceId,
		ajo_generation: entry.generation,
		ajo_sequence: String(entry.sequence),
	}
	await remote.driver.upload({
		token,
		fileId: ledger.payloadFileId,
		name: `${prefix}.age`,
		parent,
		totalBytes: payload.size,
		appProperties: { ...properties, ajo_kind: 'payload' },
		read: (offset, length) => readBytes(paths.payload, offset, length),
		saveOffset: () => {},
	})
	const payloadVersion = (await remote.driver.verify({
		token,
		expected: { id: ledger.payloadFileId, size: payload.size, sha256: ciphertextHash, parent },
		digest: remoteDigest,
	})).version
	const descriptorHash = sha256File(paths.descriptor)
	await remote.driver.upload({
		token,
		fileId: ledger.descriptorFileId,
		name: `${prefix}.unit.tsv`,
		parent,
		totalBytes: descriptor.size,
		appProperties: { ...properties, ajo_kind: 'descriptor' },
		read: (offset, length) => readBytes(paths.descriptor, offset, length),
		saveOffset: () => {},
	})
	const descriptorVersion = (await remote.driver.verify({
		token,
		expected: { id: ledger.descriptorFileId, size: descriptor.size, sha256: descriptorHash, parent },
		digest: remoteDigest,
	})).version
	writeAtomic(path, encodeRemote({ ...ledger, payloadVersion, descriptorVersion, verified: true }))
	const units = entry.state.remoteUnits.get(entry.generation)
	if (units && units[entry.sequence]) units[entry.sequence].verified = true
	entry.state.remoteVerified += 1
	entry.state.pending = Math.max(0, entry.state.pending - 1)
	entry.state.protectedMs = protectedForSource(entry.state)
	entry.state.remoteFailure = ''
	return true
}

const retireGeneration = async (context, state, sourceId, generation, listed, token) => {
	const remote = context.remote
	const ledgerRoot = `${REMOTE_ROOT}/${sourceId}/${generation}`
	const generationRoot = `${SPOOL_ROOT}/${sourceId}/${generation}`
	const ledgers = []
	if (details(ledgerRoot)) {
		for (const name of listDirectory(ledgerRoot)) {
			const ledger = readLedger(`${ledgerRoot}/${name}`)
			if (ledger) ledgers.push(ledger)
		}
	}
	// Closure before the first delete: every object this pass is about to
	// remove must be visible in the complete catalog. A listing that cannot
	// see them cannot be trusted to see anything else either.
	for (const ledger of ledgers) {
		for (const fileId of [ledger.payloadFileId, ledger.descriptorFileId]) {
			if (!listed.has(fileId)) {
				fail(`retirement closure failed: ${fileId} is not in the catalog`)
			}
		}
	}
	// Remote objects first, ledgers second, spool last: an interruption at
	// any point leaves remnants the next pass retires again, never a spool
	// entry whose remote half silently vanished.
	for (const ledger of ledgers) {
		await remote.driver.remove({ token, fileId: ledger.payloadFileId })
		await remote.driver.remove({ token, fileId: ledger.descriptorFileId })
	}
	if (details(ledgerRoot)) {
		for (const name of listDirectory(ledgerRoot)) removeRegular(`${ledgerRoot}/${name}`)
	}
	if (details(generationRoot)) {
		for (const name of listDirectory(generationRoot)) removeRegular(`${generationRoot}/${name}`)
	}
	state.remoteUnits.delete(generation)
	let verified = 0
	for (const units of state.remoteUnits.values()) {
		for (const unit of units) if (unit?.verified) verified += 1
	}
	state.remoteVerified = verified
	console.log(`[ajo] backup_gc\t${state.app}\t${state.encodedFile}\t${generation}\t${ledgers.length}`)
}

const retirePass = async context => {
	const remote = context.remote
	const retain = context.config.retainGenerations
	if (!retain || remote.queue.length || remote.reauth) return
	const now = Date.now()
	if (now < remote.gcAfterMs) return
	remote.gcAfterMs = now + context.config.generationSeconds * 1000
	const token = await remoteToken(context)
	const catalog = await remote.driver.list({ token, parent: remote.connection.rootId })
	const listed = new Set(catalog.map(file => file.id))
	for (const [sourceId, state] of context.sources) {
		if (!state.present || state.recoveryBlocked || state.discoveryFailure) continue
		if (!remote.scanned.has(sourceId)) continue
		const generations = []
		for (const [generation, units] of state.remoteUnits) {
			if (!units.length) continue
			generations.push({
				id: generation,
				lastMs: units[units.length - 1].capturedMs,
				complete: units.every(unit => unit !== undefined && unit.verified),
				current: generation === state.generation,
			})
		}
		const { remove } = retire({ generations, retain })
		for (const generation of remove) {
			await retireGeneration(context, state, sourceId, generation, listed, token)
		}
	}
}

const pumpRemote = async context => {
	const remote = context.remote
	if (!remote || remote.reauth || remote.busy) return
	remote.busy = true
	try {
		for (const [sourceId, state] of context.sources) {
			if (!state.present || state.recoveryBlocked || state.discoveryFailure) continue
			if (remote.scanned.has(sourceId)) continue
			try {
				remoteScan(context, state, sourceId)
				remote.scanned.add(sourceId)
			} catch (error) {
				state.remoteFailure = 'off_host_failed'
				console.error(`[ajo] [error] backup_upload\t${state.app}\t${state.encodedFile}\t${message(error)}`)
			}
		}
		while (remote.queue.length) {
			const entry = remote.queue[0]
			try {
				const uploaded = await uploadUnit(context, entry)
				remote.queue.shift()
				if (uploaded) {
					console.log(`[ajo] backup_upload\t${entry.state.app}\t${entry.state.encodedFile}\t${sequenceName(entry.sequence)}`)
					publish(context)
				} else {
					// A queued unit whose spool pair vanished was truncated or
					// retired; it is no longer awaiting off-host protection.
					entry.state.pending = Math.max(0, entry.state.pending - 1)
				}
			} catch (error) {
				if (error instanceof ReauthorizationRequired) {
					remote.reauth = true
					console.error(`[ajo] [error] backup_upload\treauth_required\t${message(error)}`)
					break
				}
				entry.state.remoteFailure = 'off_host_failed'
				console.error(`[ajo] [error] backup_upload\t${entry.state.app}\t${entry.state.encodedFile}\t${message(error)}`)
				// The failed head rotates to the back so one broken unit
				// cannot starve the other sources; the cadence retries it.
				remote.queue.push(remote.queue.shift())
				break
			}
		}
		try {
			await retirePass(context)
		} catch (error) {
			// A refused or failed retirement never degrades protection: the
			// spool and the remote objects are intact and the next window
			// retries from scratch.
			console.error(`[ajo] [error] backup_gc\t${message(error)}`)
		}
	} catch (error) {
		console.error(`[ajo] [error] backup_upload\tpump\t${message(error)}`)
	} finally {
		remote.busy = false
		publish(context)
	}
}

const discover = context => {
	for (const state of context.sources.values()) state.present = false
	context.discoveryFailed = false
	const apps = []
	for (const appName of listDirectory(DATA_ROOT)) {
		if (!isAppName(appName) || appName.startsWith('.') || appName.includes('.pre-restore')) continue
		const appRoot = `${DATA_ROOT}/${appName}`
		try {
			const appDetails = stat(appRoot)
			if (appDetails.type !== 'directory') continue
			apps.push({ name: appName, root: appRoot })
			const files = listDirectory(appRoot)
			for (const state of context.sources.values()) {
				if (state.app === appName) state.discoveryFailure = ''
			}
			for (const file of files) {
				if (!isSqliteFile(file)) continue
				const id = sourceIdentity(appName, file)
				let state = context.sources.get(id)
				if (!state) {
					state = sourceState(appName, file)
					context.sources.set(id, state)
				}
				state.present = true
				if (context.reusable.has(id)) {
					state.reusableGenerations = context.reusable.get(id)
					state.forceGeneration = state.reusableGenerations.length > 0
					context.reusable.delete(id)
				}
				if (takeRecoveryBreak(context.broken, id)) {
					state.forceGeneration = true
					state.recoveryReason = 'recovery_integrity_failure'
				}
				if (context.blocked.has(id)) {
					state.recoveryBlocked = true
					state.failure = 'recovery_failure'
				}
				if (state.recipientId && state.recipientId !== context.config.recipientId) {
					state.forceGeneration = true
					if (!state.recoveryReason) state.recoveryReason = 'recipient_changed'
				}
			}
		} catch (error) {
			context.discoveryFailed = true
			let affected = false
			for (const state of context.sources.values()) {
				if (state.app !== appName) continue
				state.present = true
				state.discoveryFailure = 'discovery_failed'
				affected = true
			}
			console.error(`[ajo] [error] backup_discovery\t${appName}\t${affected ? 'source_failure' : 'app_failure'}\t${message(error)}`)
		}
	}
	return apps
}

const publish = context => {
	const states = [...context.sources.values()].filter(state => state.present)
	const reason = projectionReason({
		recoveryDegraded: context.recoveryDegraded,
		recoveryFailed: context.recoveryFailed,
		sourceFailed: context.discoveryFailed,
		watcherFailure: context.watcherFailure,
		states,
	})
	const offHost = offHostState({
		connected: context.remote !== undefined,
		reauthRequired: context.remote?.reauth === true,
		anyFailed: false,
		anyDegraded: states.some(state => state.remoteFailure !== ''),
	})
	const lines = [
		'ajo.bkp.state/v1',
		`generated\t${Math.floor(Date.now() / 1000)}`,
		`result\t${reason ? 'degraded' : 'ready'}`,
		`reason\t${reason}`,
		'scope\tsqlite-only',
		`off_host\t${offHost}`,
		`writer_key_id\t${context.writer.keyId}`,
		`writer_public_key_ed25519\t${base64Encode(context.writer.publicBytes)}`,
		`age_recipient_fingerprint\t${context.config.recipientId}`,
		'source\tapp\tfile\tgeneration\tlast_sequence\tlast_capture_epoch\tpending_units\tstatus\treason\tverified_units\tprotected_through_epoch',
	]
	states.sort((left, right) => left.app.localeCompare(right.app) || left.encodedFile.localeCompare(right.encodedFile))
	for (const state of states) {
		const status = state.discoveryFailure || state.recoveryBlocked ||
			(state.failure && state.failure !== 'clock_discontinuity') ? 'failed' : 'pending'
		lines.push([
			'source', state.app, state.encodedFile, state.generation ?? '-',
			state.sequence < 0 ? '-' : state.sequence,
			state.lastCaptureMs ? Math.floor(state.lastCaptureMs / 1000) : '-',
			state.pending, status, state.recoveryBlocked ? 'recovery_failure' :
				state.recoveryReason || state.discoveryFailure || state.failure,
			state.remoteVerified,
			state.protectedMs ? Math.floor(state.protectedMs / 1000) : '-',
		].join('\t'))
	}
	lines.push('')
	writeAtomic(PROJECTION_PATH, lines.join('\n'))
}

const reconcileWatchers = (apps, context, wake) => {
	context.watcherFailure = false
	const expected = new Set(apps.map(entry => entry.root))
	for (const [root, dispose] of context.watchers) {
		if (!expected.has(root)) {
			dispose()
			context.watchers.delete(root)
		}
	}
	for (const entry of apps) {
		if (context.watchers.has(entry.root)) continue
		try {
			context.watchers.set(entry.root, watchDirectory(entry.root, () => {
				const dispose = context.watchers.get(entry.root)
				if (dispose) dispose()
				context.watchers.delete(entry.root)
				wake()
			}))
		} catch (error) {
			context.watcherFailure = true
			console.error(`[ajo] [warning] backup_watch\tpolling_only\t${entry.name}\t${message(error)}`)
		}
	}
}

const cycle = (context, wake) => {
	probeDirectory(SPOOL_ROOT)
	probeDirectory(PRIVATE_ROOT)
	const apps = discover(context)
	for (const state of context.sources.values()) {
		if (!state.present) closeObserver(state)
	}
	reconcileWatchers(apps, context, wake)
	publish(context)
	for (const state of context.sources.values()) {
		if (!state.present || state.discoveryFailure || state.recoveryBlocked) continue
		let currentGlance
		try {
			const currentDataVersion = sampleDataVersion(state)
			const generationDue = state.forceGeneration || !state.generation || shouldRotate({
				nowMs: Math.floor(Date.now()),
				startedMs: state.startedMs,
				units: state.units,
				generationSeconds: context.config.generationSeconds,
				maximumUnits: MAXIMUM_UNITS,
			})
			let statChanged = false
			if (generationDue || currentDataVersion === undefined || state.dataVersion === undefined ||
				currentDataVersion !== state.dataVersion) {
				currentGlance = glance(state.path)
				statChanged = glanceChanged(state.glance, currentGlance)
			}
			if (!shouldCapture({
				generationDue,
				previousDataVersion: state.dataVersion,
				currentDataVersion,
				statChanged,
			})) {
				state.failure = ''
				continue
			}
			if (!currentGlance) currentGlance = glance(state.path)
			const outcome = capture(state, currentGlance, currentDataVersion, context)
			console.log(`[ajo] backup_capture\t${state.app}\t${state.encodedFile}\t${outcome.emitted ? 'unit' : 'no-op'}`)
		} catch (error) {
			state.failure = 'capture_failed'
			console.error(`[ajo] [error] backup_capture\t${state.app}\t${state.encodedFile}\t${message(error)}`)
		}
		publish(context)
	}
	publish(context)
	pumpRemote(context)
}

const run = async () => {
	const config = configure()
	initialize()
	const writer = loadWriter()
	const recovery = recover(writer)
	const context = {
		config,
		writer,
		sources: recovery.sources,
		broken: recovery.broken,
		blocked: recovery.blocked,
		reusable: recovery.reusable,
		recoveryDegraded: recovery.degraded,
		recoveryFailed: recovery.failed,
		discoveryFailed: false,
		watcherFailure: false,
		watchers: new Map(),
		clock: undefined,
		remote: undefined,
	}
	context.remote = createRemoteContext(config)
	let timer
	let debounce
	let stopped = false
	let busy = false
	let rejectRun
	let resolveRun
	const stop = () => {
		if (stopped) return
		stopped = true
		if (timer !== undefined) clearTimeout(timer)
		if (debounce !== undefined) clearTimeout(debounce)
		for (const dispose of context.watchers.values()) dispose()
		context.watchers.clear()
		for (const state of context.sources.values()) closeObserver(state)
	}
	const fatal = error => {
		stop()
		rejectRun(error)
	}
	const schedule = delay => {
		if (stopped || timer !== undefined || debounce !== undefined) return
		timer = setTimeout(tick, delay)
	}
	const wake = () => {
		if (stopped || busy || timer === undefined && debounce !== undefined) return
		if (timer !== undefined) {
			clearTimeout(timer)
			timer = undefined
		}
		debounce = setTimeout(() => {
			debounce = undefined
			tick()
		}, WATCH_DEBOUNCE_MS)
	}
	const tick = () => {
		timer = undefined
		if (stopped || busy) return
		busy = true
		try {
			cycle(context, wake)
			busy = false
			schedule(config.cadenceSeconds * 1000)
		} catch (error) {
			busy = false
			fatal(error)
		}
	}
	app.onShutdown(() => {
		stop()
		if (resolveRun) resolveRun()
	})
	cycle(context, wake)
	console.log(`[ajo] backup coordinator ready\tcadence=${config.cadenceSeconds}\tscope=sqlite-only`)
	schedule(config.cadenceSeconds * 1000)
	await new Promise((resolve, reject) => {
		resolveRun = resolve
		rejectRun = reject
	})
}

try {
	await run()
} catch (error) {
	throw `ajo_backup_coordinator_error\t${message(error)}`
}
