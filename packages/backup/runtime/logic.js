const APP = /^[a-z0-9](?:[a-z0-9-]{0,30}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,30}[a-z0-9])?)?$/
const HASH = /^[0-9a-f]{64}$/
const GENERATION = /^[0-9a-f]{32}$/
const DECIMAL = /^(0|[1-9][0-9]*)$/
const BECH32 = 'qpzry9x8gf2tvdw0s3jn54khce6mua7l'

// runtime:fs rejects the 4097th listDirectory entry. Each completed unit owns
// one payload and one descriptor, while the current head and capture scratch
// files share the same generation directory. The reserve keeps recovery well
// below that hard engine boundary.
export const ENGINE_DIRECTORY_ENTRY_LIMIT = 4096
export const GENERATION_WORKING_ENTRIES = 4
export const GENERATION_ENTRY_RESERVE = 256
export const MAXIMUM_UNITS = 1800

/** @typedef {{size: number, mtime: number}} FileSignature */
/** @typedef {{database: FileSignature, wal: FileSignature | null}} Glance */

/** The exact App grammar shared by deploy-created data leaves. */
/** @param {unknown} name */
export const isAppName = name => typeof name === 'string' && APP.test(name)

/** Every direct regular file ending in `.sqlite` is a v1 source. */
/** @param {unknown} name */
export const isSqliteFile = name => typeof name === 'string' && name.length > 7 &&
	!name.includes('/') && !name.includes('\\') && name.endsWith('.sqlite')

/** @param {number} checksum */
const bech32Step = checksum => {
	const high = checksum >>> 25
	let next = (checksum & 0x1ffffff) << 5
	if (high & 1) next ^= 0x3b6a57b2
	if (high & 2) next ^= 0x26508e6d
	if (high & 4) next ^= 0x1ea119fa
	if (high & 8) next ^= 0x3d4233dd
	if (high & 16) next ^= 0x2a1462b3
	return next >>> 0
}

/** Validate the canonical age X25519 recipient accepted by the runtime. */
/** @param {unknown} encoded */
export const isAgeRecipient = encoded => {
	if (typeof encoded !== 'string' || encoded.length !== 62 ||
		!encoded.startsWith('age1') || encoded !== encoded.toLowerCase()) return false
	let checksum = 1
	for (const character of 'age') checksum = bech32Step(checksum) ^ (character.charCodeAt(0) >>> 5)
	checksum = bech32Step(checksum)
	for (const character of 'age') checksum = bech32Step(checksum) ^ (character.charCodeAt(0) & 31)
	let accumulator = 0
	let bits = 0
	let output = 0
	for (let index = 4; index < encoded.length; index++) {
		const value = BECH32.indexOf(encoded[index])
		if (value < 0) return false
		checksum = bech32Step(checksum) ^ value
		if (index >= encoded.length - 6) continue
		accumulator = (accumulator << 5) | value
		bits += 5
		if (bits >= 8) {
			bits -= 8
			output++
			accumulator &= bits ? (1 << bits) - 1 : 0
		}
	}
	return (checksum >>> 0) === 1 && output === 32 && bits < 5 &&
		(accumulator << (8 - bits)) === 0
}

/**
 * Descriptor and projection values stay ASCII without excluding legal Linux
 * filenames. Unreserved bytes remain readable; every other UTF-8 byte is
 * represented by canonical uppercase percent encoding.
 * @param {string} name
 */
export const encodeFileName = name => {
	if (typeof name !== 'string' || !name || name.includes('/') || name.includes('\\')) {
		throw new Error('source file name must be one non-empty path segment')
	}
	return encodeURIComponent(name).replace(/[!'()*]/g,
		character => `%${character.charCodeAt(0).toString(16).toUpperCase()}`)
}

/** @param {string} value */
export const decodeFileName = value => {
	if (typeof value !== 'string' || !value || value.length > 768 ||
		/%(?![0-9A-F]{2})/.test(value)) throw new Error('source file name encoding is invalid')
	let decoded
	try { decoded = decodeURIComponent(value) } catch { throw new Error('source file name encoding is invalid') }
	if (encodeFileName(decoded) !== value) throw new Error('source file name encoding is not canonical')
	return decoded
}

/** @param {unknown} value @returns {value is FileSignature} */
const validFileSignature = value => {
	if (value === null || typeof value !== 'object') return false
	const signature = /** @type {Record<string, unknown>} */ (value)
	return typeof signature.size === 'number' && typeof signature.mtime === 'number' &&
		Number.isSafeInteger(signature.size) && signature.size >= 0 &&
		Number.isFinite(signature.mtime) && signature.mtime >= 0
}

/** @param {Glance | undefined} previous @param {Glance} current */
export const glanceChanged = (previous, current) => {
	if (!validFileSignature(current.database) ||
		(current.wal !== null && !validFileSignature(current.wal))) {
		throw new Error('glance signature is invalid')
	}
	if (!previous) return true
	return previous.database.size !== current.database.size ||
		previous.database.mtime !== current.database.mtime ||
		(previous.wal === null) !== (current.wal === null) ||
		(previous.wal !== null && current.wal !== null &&
			(previous.wal.size !== current.wal.size || previous.wal.mtime !== current.wal.mtime))
}

/**
 * A persistent SQLite data_version sample is the capture frontier. The file
 * signature is used only when that sample cannot be obtained.
 * @param {{generationDue: boolean, previousDataVersion: number | undefined, currentDataVersion: number | undefined, statChanged: boolean}} options
 */
export const shouldCapture = ({
	generationDue,
	previousDataVersion,
	currentDataVersion,
	statChanged,
}) => {
	if (typeof generationDue !== 'boolean' || typeof statChanged !== 'boolean' ||
		![previousDataVersion, currentDataVersion].every(value => value === undefined ||
			Number.isSafeInteger(value) && value >= 0)) throw new Error('capture decision inputs are invalid')
	if (generationDue) return true
	if (currentDataVersion !== undefined) {
		return previousDataVersion === undefined || currentDataVersion !== previousDataVersion
	}
	return statChanged
}

/**
 * Select the projection reason without allowing a general recovery reason to
 * hide the specific recipient-rotation label.
 * @param {{recoveryDegraded: boolean, recoveryFailed: boolean, sourceFailed: boolean, watcherFailure: boolean, states: Array<{failure?: string, discoveryFailure?: string, recoveryReason?: string, recoveryBlocked?: boolean}>}} context
 */
export const projectionReason = ({
	recoveryDegraded,
	recoveryFailed,
	sourceFailed,
	watcherFailure,
	states,
}) => {
	if (recoveryDegraded || states.some(state =>
		state.recoveryReason && state.recoveryReason !== 'recipient_changed')) {
		return 'recovery_integrity_failure'
	}
	if (states.some(state => state.failure === 'clock_discontinuity')) return 'clock_discontinuity'
	if (states.some(state => state.recoveryReason === 'recipient_changed')) return 'recipient_changed'
	if (recoveryFailed || states.some(state => state.recoveryBlocked)) return 'recovery_failure'
	if (sourceFailed || states.some(state => state.discoveryFailure || state.failure)) return 'source_failure'
	if (watcherFailure) return 'polling_only'
	return ''
}

/** @param {number} value */
export const sequenceName = value => {
	if (!Number.isSafeInteger(value) || value < 0 || value > 99999999999999999999) {
		throw new Error('sequence is outside the spool namespace')
	}
	return String(value).padStart(20, '0')
}

/** @param {string} spoolRoot @param {string} sourceId */
export const planSource = (spoolRoot, sourceId) => {
	if (!spoolRoot.startsWith('/') || spoolRoot.endsWith('/') || !HASH.test(sourceId)) {
		throw new Error('spool source path inputs are invalid')
	}
	return `${spoolRoot}/${sourceId}`
}

/** @param {string} sourceRoot @param {string} generation */
export const planGeneration = (sourceRoot, generation) => {
	if (!sourceRoot.startsWith('/') || sourceRoot.endsWith('/') || !GENERATION.test(generation)) {
		throw new Error('spool generation path inputs are invalid')
	}
	return `${sourceRoot}/${generation}`
}

/** @param {string} generationRoot @param {number} sequence @param {'base' | 'delta'} kind */
export const planUnit = (generationRoot, sequence, kind) => {
	if (!generationRoot.startsWith('/') || generationRoot.endsWith('/') ||
		(kind !== 'base' && kind !== 'delta')) throw new Error('spool unit path inputs are invalid')
	const position = sequenceName(sequence)
	return {
		candidate: `${generationRoot}/head-${position}.sqlite`,
		delta: `${generationRoot}/${position}.delta.tmp`,
		proof: `${generationRoot}/${position}.proof.tmp`,
		payload: `${generationRoot}/${position}.${kind}.age`,
		descriptor: `${generationRoot}/${position}.unit.tsv`,
	}
}

/**
 * A generation rolls before it can exceed either its configured age or the
 * explicit object-count ceiling. A backwards wall clock also forces a fresh
 * independent baseline.
 */
/** @param {{nowMs: number, startedMs: number, units: number, generationSeconds: number, maximumUnits: number}} options */
export const shouldRotate = ({ nowMs, startedMs, units, generationSeconds, maximumUnits }) => {
	for (const [name, value] of Object.entries({ nowMs, startedMs, units, generationSeconds, maximumUnits })) {
		if (!Number.isSafeInteger(value) || value < 0) throw new Error(`${name} is invalid`)
	}
	return units >= maximumUnits || nowMs < startedMs ||
		nowMs - startedMs >= generationSeconds * 1000
}

/**
 * A verified recovery break requires exactly one fresh generation. Consuming
 * its source ID prevents later discovery cycles from rotating every capture.
 * @param {Set<string>} brokenSources
 * @param {string} sourceId
 */
export const takeRecoveryBreak = (brokenSources, sourceId) => {
	if (!(brokenSources instanceof Set) || !HASH.test(sourceId)) {
		throw new Error('recovery break inputs are invalid')
	}
	return brokenSources.delete(sourceId)
}

/**
 * Validate the realtime-to-monotonic mapping. After a step, the current
 * sample becomes a new anchor and the prior lower bound stays frozen. One
 * stable later sample re-establishes the mapping.
 *
 * @param {{wallMs: number, monotonicMs: number, lowerBoundMs: number} | undefined} prior
 * @param {number} wallMs
 * @param {number} monotonicMs
 * @param {number} toleranceMs
 */
export const sampleClock = (prior, wallMs, monotonicMs, toleranceMs = 1000) => {
	if (![wallMs, monotonicMs, toleranceMs].every(Number.isFinite) ||
		wallMs < 0 || monotonicMs < 0 || toleranceMs < 0) throw new Error('clock sample is invalid')
	const current = {
		wallMs: Math.floor(wallMs),
		monotonicMs: Math.floor(monotonicMs),
		lowerBoundMs: prior ? prior.lowerBoundMs : Math.floor(wallMs),
	}
	if (!prior) return { healthy: true, sample: { ...current, lowerBoundMs: current.wallMs } }
	const wallElapsed = current.wallMs - prior.wallMs
	const monotonicElapsed = current.monotonicMs - prior.monotonicMs
	if (monotonicElapsed < 0 || Math.abs(wallElapsed - monotonicElapsed) > toleranceMs) {
		return { healthy: false, sample: current }
	}
	current.lowerBoundMs = Math.max(prior.lowerBoundMs, current.wallMs)
	return { healthy: true, sample: current }
}

/** @param {unknown} value */
export const isHash = value => typeof value === 'string' && HASH.test(value)
/** @param {unknown} value */
export const isGeneration = value => typeof value === 'string' && GENERATION.test(value)
/** @param {unknown} value */
export const isDecimal = value => typeof value === 'string' && DECIMAL.test(value)
