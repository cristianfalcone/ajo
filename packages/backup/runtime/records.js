import { isFileId } from './drive.js'

const CONNECTION_SCHEMA = 'ajo.bkp.drive/v1'
const REMOTE_SCHEMA = 'ajo.bkp.remote/v1'

const DECIMAL = /^(0|[1-9][0-9]*)$/
const safeDecimal = (/** @type {string} */ value) => DECIMAL.test(value) && Number.isSafeInteger(Number(value))
const TOKEN = /^[\x21-\x7e]{1,4096}$/

/** @type {(reason: string) => never} */
const fail = reason => { throw new Error(reason) }

/** @param {string} text @param {string} schema @param {string[]} names */
const parseRecord = (text, schema, names) => {
	if (typeof text !== 'string' || !text || text.length > 16384) fail(`${schema} record is not bounded text`)
	const lines = text.split('\n')
	if (lines[lines.length - 1] === '') lines.pop()
	if (lines.shift() !== schema) fail(`record schema is not ${schema}`)
	if (lines.length !== names.length) fail(`${schema} record does not have exactly ${names.length} fields`)
	/** @type {Record<string, string>} */
	const record = {}
	for (let index = 0; index < names.length; index++) {
		const parts = lines[index].split('\t')
		if (parts.length !== 2 || parts[0] !== names[index] || !parts[1]) {
			fail(`${schema} field ${names[index]} is missing or malformed`)
		}
		record[names[index]] = parts[1]
	}
	return record
}

/** @param {Record<string, string>} record @param {string} schema @param {string[]} names */
const encodeRecord = (record, schema, names) => {
	const lines = [schema]
	for (const name of names) {
		const value = record[name]
		if (typeof value !== 'string' || !value || /[\t\n]/.test(value)) {
			fail(`${schema} field ${name} is missing or malformed`)
		}
		lines.push(`${name}\t${value}`)
	}
	lines.push('')
	return lines.join('\n')
}

// Each connection field and the key the entries read it by.
const CONNECTION = [
	['client_id', 'clientId'],
	['client_secret', 'clientSecret'],
	['refresh_token', 'refreshToken'],
	['permission_id', 'permissionId'],
	['root_id', 'rootId'],
]
const CONNECTION_FIELDS = CONNECTION.map(([field]) => field)

/** @param {Record<string, string>} record */
const checkConnection = record => {
	for (const field of CONNECTION_FIELDS) {
		if (!TOKEN.test(record[field])) fail(`connection field ${field} is not printable ASCII`)
	}
	if (!isFileId(record.root_id)) fail('connection root_id is not a Drive file ID')
}

/**
 * The connection record the SSH ceremony seals into the private root. Every
 * field is required; the root must be a plausible Drive file ID.
 * @param {string} text
 */
export const parseConnection = text => {
	const record = parseRecord(text, CONNECTION_SCHEMA, CONNECTION_FIELDS)
	checkConnection(record)
	return Object.fromEntries(CONNECTION.map(([field, key]) => [key, record[field]]))
}

/**
 * The same rules apply before the ceremony writes, so the record it seals
 * always parses.
 * @param {Record<string, string>} connection
 */
export const encodeConnection = connection => {
	const record = Object.fromEntries(CONNECTION.map(([field, key]) => [field, connection[key]]))
	checkConnection(record)
	return encodeRecord(record, CONNECTION_SCHEMA, CONNECTION_FIELDS)
}

const REMOTE_FIELDS = ['source', 'generation', 'sequence', 'captured_ms',
	'payload_file_id', 'payload_version', 'descriptor_file_id', 'descriptor_version', 'verified']

/**
 * One unit's remote ledger. IDs are durably bound (verified 0) before any
 * create so a crash never allocates a second identity; versions arrive with
 * the completed verification (verified 1).
 * @param {{source: string, generation: string, sequence: number, capturedMs: number, payloadFileId: string, payloadVersion?: string, descriptorFileId: string, descriptorVersion?: string, verified: boolean}} record
 */
export const encodeRemote = record => {
	if (!Number.isSafeInteger(record.sequence) || record.sequence < 0 ||
		!Number.isSafeInteger(record.capturedMs) || record.capturedMs < 0) {
		fail('remote ledger numbering is invalid')
	}
	if (!isFileId(record.payloadFileId) || !isFileId(record.descriptorFileId)) {
		fail('remote ledger file IDs are invalid')
	}
	if (record.verified && !(record.payloadVersion && record.descriptorVersion)) {
		fail('a verified remote ledger requires both object versions')
	}
	return encodeRecord({
		source: record.source,
		generation: record.generation,
		sequence: String(record.sequence),
		captured_ms: String(record.capturedMs),
		payload_file_id: record.payloadFileId,
		payload_version: record.payloadVersion ?? '-',
		descriptor_file_id: record.descriptorFileId,
		descriptor_version: record.descriptorVersion ?? '-',
		verified: record.verified ? '1' : '0',
	}, REMOTE_SCHEMA, REMOTE_FIELDS)
}

/** @param {string} text */
export const parseRemote = text => {
	const record = parseRecord(text, REMOTE_SCHEMA, REMOTE_FIELDS)
	if (!safeDecimal(record.sequence) || !safeDecimal(record.captured_ms) ||
		!isFileId(record.payload_file_id) || !isFileId(record.descriptor_file_id) ||
		(record.verified !== '0' && record.verified !== '1')) {
		fail('remote ledger record is invalid')
	}
	const verified = record.verified === '1'
	if (verified && (record.payload_version === '-' || record.descriptor_version === '-')) {
		fail('a verified remote ledger requires both object versions')
	}
	return {
		source: record.source,
		generation: record.generation,
		sequence: Number(record.sequence),
		capturedMs: Number(record.captured_ms),
		payloadFileId: record.payload_file_id,
		payloadVersion: record.payload_version === '-' ? undefined : record.payload_version,
		descriptorFileId: record.descriptor_file_id,
		descriptorVersion: record.descriptor_version === '-' ? undefined : record.descriptor_version,
		verified,
	}
}

/**
 * Which generations of one source retention may retire. Coverage outranks
 * space: nothing is removable unless a strictly newer, fully verified
 * generation survives it, and the newest `retain` complete generations plus
 * the current capture generation are always kept.
 * @param {{generations: Array<{id: string, lastMs: number, complete: boolean, current: boolean}>, retain: number}} options
 */
export const retire = ({ generations, retain }) => {
	const complete = generations.filter(generation => generation.complete)
		.sort((left, right) => right.lastMs - left.lastMs)
	const kept = complete.slice(0, retain)
	if (!kept.length) return { remove: [] }
	const boundary = kept[kept.length - 1].lastMs
	return {
		remove: generations
			.filter(generation => !generation.current && generation.lastMs < boundary)
			.map(generation => generation.id),
	}
}

/**
 * The single off-host health word the projection publishes. Reauthorization
 * outranks degradation because only the owner ceremony can clear it.
 * @param {{connected: boolean, reauthRequired: boolean, anyDegraded: boolean}} evidence
 */
export const offHostState = ({ connected, reauthRequired, anyDegraded }) => {
	if (!connected) return 'disconnected'
	if (reauthRequired) return 'reauth_required'
	if (anyDegraded) return 'degraded'
	return 'ready'
}
