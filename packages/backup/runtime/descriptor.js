import { decodeFileName, isAppName, isDecimal, isGeneration, isHash } from './logic.js'

export const UNIT_SCHEMA = 'ajo.bkp.unit/v1'
export const MAX_DESCRIPTOR_BYTES = 16 * 1024

const FIELDS = [
	'schema',
	'app',
	'file',
	'generation',
	'sequence',
	'kind',
	'source_time_lower_bound_ms',
	'source_monotonic_ms',
	'plaintext_sha256',
	'plaintext_bytes',
	'ciphertext_sha256',
	'ciphertext_bytes',
	'parent_plaintext_sha256',
	'result_image_sha256',
	'unit_format',
	'encryption_format',
	'age_recipient_fingerprint',
	'producer',
	'writer_key_id',
]

const FORMATS = new Set(['sqlite/v3', 'ajo.pages/v1'])
const ENCRYPTION = 'age/v1-x25519'
const PRODUCER = 'ajo-backup/1'
const SIGNATURE = /^[A-Za-z0-9+/]{86}$/
const ASCII = /^[\x20-\x7e]*$/

/** @typedef {Record<(typeof FIELDS)[number], string>} UnitDescriptor */

/** @param {string} text */
const bytes = text => new TextEncoder().encode(text)

/** @param {Uint8Array} input */
export const base64Encode = input => {
	const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'
	let result = ''
	for (let offset = 0; offset < input.length; offset += 3) {
		const remaining = input.length - offset
		const value = (input[offset] << 16) |
			((remaining > 1 ? input[offset + 1] : 0) << 8) |
			(remaining > 2 ? input[offset + 2] : 0)
		result += alphabet[(value >>> 18) & 63]
		result += alphabet[(value >>> 12) & 63]
		if (remaining > 1) result += alphabet[(value >>> 6) & 63]
		if (remaining > 2) result += alphabet[value & 63]
	}
	return result
}

/** @param {string} input */
export const base64Decode = input => {
	if (!SIGNATURE.test(input)) throw new Error('descriptor signature encoding is invalid')
	const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'
	const output = new Uint8Array(64)
	let accumulator = 0
	let bits = 0
	let offset = 0
	for (const character of input) {
		const value = alphabet.indexOf(character)
		if (value < 0) throw new Error('descriptor signature encoding is invalid')
		accumulator = (accumulator << 6) | value
		bits += 6
		if (bits >= 8) {
			bits -= 8
			output[offset++] = (accumulator >>> bits) & 255
			accumulator &= bits ? (1 << bits) - 1 : 0
		}
	}
	if (offset !== 64 || accumulator !== 0) throw new Error('descriptor signature encoding is invalid')
	return output
}

/** @param {UnitDescriptor} record */
const validate = record => {
	if (record.schema !== UNIT_SCHEMA) throw new Error('descriptor schema is unsupported')
	if (!isAppName(record.app)) throw new Error('descriptor app is invalid')
	decodeFileName(record.file)
	if (!isGeneration(record.generation)) throw new Error('descriptor generation is invalid')
	if (!isDecimal(record.sequence)) throw new Error('descriptor sequence is invalid')
	const sequence = Number(record.sequence)
	if (!Number.isSafeInteger(sequence)) throw new Error('descriptor sequence is too large')
	if (!['base', 'delta'].includes(record.kind) || (sequence === 0) !== (record.kind === 'base')) {
		throw new Error('descriptor kind does not match its sequence')
	}
	for (const field of ['source_time_lower_bound_ms', 'source_monotonic_ms',
		'plaintext_bytes', 'ciphertext_bytes']) {
		if (!isDecimal(record[field]) || !Number.isSafeInteger(Number(record[field]))) {
			throw new Error(`descriptor ${field} is invalid`)
		}
	}
	if (record.source_time_lower_bound_ms === '0') throw new Error('descriptor source time is invalid')
	if (record.plaintext_bytes === '0' || record.ciphertext_bytes === '0') {
		throw new Error('descriptor byte counts must be positive')
	}
	for (const field of ['plaintext_sha256', 'ciphertext_sha256', 'result_image_sha256',
		'age_recipient_fingerprint', 'writer_key_id']) {
		if (!isHash(record[field])) throw new Error(`descriptor ${field} is invalid`)
	}
	if (sequence === 0 ? record.parent_plaintext_sha256 !== '-' : !isHash(record.parent_plaintext_sha256)) {
		throw new Error('descriptor parent plaintext hash is invalid')
	}
	if (sequence === 0 && record.result_image_sha256 !== record.plaintext_sha256) {
		throw new Error('base result image hash does not match its plaintext')
	}
	if (!FORMATS.has(record.unit_format) ||
		(record.kind === 'base') !== (record.unit_format === 'sqlite/v3')) {
		throw new Error('descriptor unit format is invalid')
	}
	if (record.encryption_format !== ENCRYPTION) throw new Error('descriptor encryption format is unsupported')
	if (record.producer !== PRODUCER) throw new Error('descriptor producer is unsupported')
	for (const field of FIELDS) {
		if (!ASCII.test(record[field]) || record[field].includes('\t')) {
			throw new Error(`descriptor ${field} contains forbidden bytes`)
		}
	}
}

/** @param {UnitDescriptor} record */
export const encodeUnsignedDescriptor = record => {
	validate(record)
	const text = `${FIELDS.map(field => `${field}\t${record[field]}`).join('\n')}\n`
	if (bytes(text).length + 110 > MAX_DESCRIPTOR_BYTES) throw new Error('descriptor exceeds 16384 bytes')
	return text
}

/** @param {UnitDescriptor} record @param {(message: Uint8Array) => Uint8Array} signer */
export const encodeDescriptor = (record, signer) => {
	const unsigned = encodeUnsignedDescriptor(record)
	const signature = signer(bytes(unsigned))
	if (!(signature instanceof Uint8Array) || signature.length !== 64) {
		throw new Error('descriptor signer returned an invalid signature')
	}
	return `${unsigned}signature_ed25519\t${base64Encode(signature)}\n`
}

/** @param {string} text */
export const parseDescriptor = text => {
	if (typeof text !== 'string' || !text.endsWith('\n') || text.includes('\r') ||
		text.includes('\0') || bytes(text).length > MAX_DESCRIPTOR_BYTES) {
		throw new Error('descriptor framing is invalid')
	}
	const lines = text.slice(0, -1).split('\n')
	if (lines.length !== FIELDS.length + 1) throw new Error('descriptor field count is invalid')
	/** @type {Record<string, string>} */
	const values = {}
	for (let index = 0; index < FIELDS.length; index++) {
		const at = lines[index].indexOf('\t')
		if (at < 0 || lines[index].indexOf('\t', at + 1) >= 0 ||
			lines[index].slice(0, at) !== FIELDS[index]) throw new Error('descriptor field order is invalid')
		values[FIELDS[index]] = lines[index].slice(at + 1)
	}
	const signatureLine = lines[lines.length - 1]
	const at = signatureLine.indexOf('\t')
	if (at < 0 || signatureLine.indexOf('\t', at + 1) >= 0 ||
		signatureLine.slice(0, at) !== 'signature_ed25519') {
		throw new Error('descriptor signature field is invalid')
	}
	const signatureText = signatureLine.slice(at + 1)
	const signature = base64Decode(signatureText)
	const record = /** @type {UnitDescriptor} */ (values)
	validate(record)
	const unsigned = `${lines.slice(0, FIELDS.length).join('\n')}\n`
	return { record, unsigned, signature, signatureText }
}

/** @param {string} text @param {(message: Uint8Array, signature: Uint8Array) => boolean} verifier */
export const verifyDescriptor = (text, verifier) => {
	const parsed = parseDescriptor(text)
	if (!verifier(bytes(parsed.unsigned), parsed.signature)) {
		throw new Error('descriptor signature is invalid')
	}
	return parsed.record
}

/**
 * @param {string[]} descriptors
 * @param {(message: Uint8Array, signature: Uint8Array) => boolean} verifier
 */
export const validateChain = (descriptors, verifier) => {
	/** @type {UnitDescriptor | undefined} */
	let previous
	for (let index = 0; index < descriptors.length; index++) {
		let current
		try { current = verifyDescriptor(descriptors[index], verifier) }
		catch (error) {
			return { valid: false, breakIndex: index, reason: error instanceof Error ? error.message : 'descriptor is invalid' }
		}
		if (Number(current.sequence) !== index) {
			return { valid: false, breakIndex: index, reason: 'descriptor sequence has a gap' }
		}
		if (index === 0) {
			if (current.kind !== 'base') return { valid: false, breakIndex: index, reason: 'generation has no base' }
		} else if (!previous || current.app !== previous.app || current.file !== previous.file ||
			current.generation !== previous.generation ||
			current.age_recipient_fingerprint !== previous.age_recipient_fingerprint) {
			return { valid: false, breakIndex: index, reason: 'descriptor source identity changed' }
		} else if (current.parent_plaintext_sha256 !== previous.result_image_sha256) {
			return { valid: false, breakIndex: index, reason: 'descriptor parent hash is wrong' }
		}
		previous = current
	}
	return { valid: true, breakIndex: descriptors.length, reason: '', head: previous }
}
