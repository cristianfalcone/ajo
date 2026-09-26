import { generateKeyPairSync, sign, verify, type KeyObject } from 'node:crypto'
import { describe, expect, it } from 'vitest'
import {
	encodeDescriptor,
	parseDescriptor,
	validateChain,
	verifyDescriptor,
} from '../runtime/descriptor.js'

const HASH_A = 'a'.repeat(64)
const HASH_B = 'b'.repeat(64)
const HASH_C = 'c'.repeat(64)
const GENERATION = '0123456789abcdef0123456789abcdef'

const keys = () => generateKeyPairSync('ed25519')
const signer = (privateKey: KeyObject) => (message: Uint8Array) =>
	new Uint8Array(sign(null, message, privateKey))
const verifier = (publicKey: KeyObject) => (message: Uint8Array, signature: Uint8Array) =>
	verify(null, message, publicKey, signature)

const unit = (sequence = 0, parent = '-') => ({
	schema: 'ajo.bkp.unit/v1',
	app: 'staging.demo',
	file: 'main.sqlite',
	generation: GENERATION,
	sequence: String(sequence),
	kind: sequence === 0 ? 'base' : 'delta',
	source_time_lower_bound_ms: String(1_786_406_400_000 + sequence),
	source_monotonic_ms: String(1000 + sequence),
	plaintext_sha256: sequence === 0 ? HASH_A : HASH_B,
	plaintext_bytes: sequence === 0 ? '8192' : '4140',
	ciphertext_sha256: sequence === 0 ? HASH_B : HASH_C,
	ciphertext_bytes: sequence === 0 ? '8392' : '4340',
	parent_plaintext_sha256: parent,
	result_image_sha256: sequence === 0 ? HASH_A : HASH_C,
	unit_format: sequence === 0 ? 'sqlite/v3' : 'ajo.pages/v1',
	encryption_format: 'age/v1-x25519',
	age_recipient_fingerprint: HASH_A,
	producer: 'ajo-backup/1',
	writer_key_id: HASH_C,
})

describe('unit descriptors', () => {
	it('roundtrips canonical signed bytes', () => {
		const { privateKey, publicKey } = keys()
		const text = encodeDescriptor(unit(), signer(privateKey))
		const parsed = parseDescriptor(text)

		expect(parsed.record).toEqual(unit())
		expect(parsed.unsigned.endsWith('\n')).toBe(true)
		expect(parsed.signature).toHaveLength(64)
		expect(verifyDescriptor(text, verifier(publicKey))).toEqual(unit())
	})

	it('rejects canonical-field tampering under the original signature', () => {
		const { privateKey, publicKey } = keys()
		const text = encodeDescriptor(unit(), signer(privateKey))

		expect(() => verifyDescriptor(
			text.replace('app\tstaging.demo', 'app\tstaging.other'),
			verifier(publicKey),
		)).toThrow('descriptor signature is invalid')
		expect(() => verifyDescriptor(
			text.replace(`ciphertext_sha256\t${HASH_B}`, `ciphertext_sha256\t${HASH_C}`),
			verifier(publicKey),
		)).toThrow('descriptor signature is invalid')
	})

	it('rejects malformed and truncated descriptors by exact framing', () => {
		const { privateKey } = keys()
		const text = encodeDescriptor(unit(), signer(privateKey))

		expect(() => parseDescriptor(text.slice(0, -1))).toThrow('descriptor framing is invalid')
		expect(() => parseDescriptor(text.replace('app\t', 'unknown\t'))).toThrow('descriptor field order is invalid')
		expect(() => encodeDescriptor({ ...unit(), file: 'bad%2fname.sqlite' }, signer(privateKey)))
			.toThrow('source file name encoding is invalid')
		expect(() => encodeDescriptor({ ...unit(), result_image_sha256: HASH_B }, signer(privateKey)))
			.toThrow('base result image hash does not match its plaintext')
	})
	it('writes unpadded standard base64 and reads only its canonical form', () => {
		const { privateKey, publicKey } = keys()
		const text = encodeDescriptor(unit(), signer(privateKey))
		const { signature, signatureText } = parseDescriptor(text)
		const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'
		const last = signatureText.at(-1)!
		const variant = `${text.slice(0, -2)}${alphabet[alphabet.indexOf(last) | 1]}\n`

		expect(signatureText).toBe(Buffer.from(signature).toString('base64').replace(/=+$/, ''))
		expect(() => verifyDescriptor(variant, verifier(publicKey))).toThrow('descriptor signature encoding is invalid')
	})
})

describe('descriptor chains', () => {
	it('accepts one base followed by contiguous result-image-linked deltas', () => {
		const { privateKey, publicKey } = keys()
		const base = unit()
		const delta = unit(1, base.result_image_sha256)
		const descriptors = [base, delta].map(record => encodeDescriptor(record, signer(privateKey)))

		expect(validateChain(descriptors, verifier(publicKey))).toEqual({
			valid: true,
			breakIndex: 2,
			reason: '',
			records: [base, delta],
		})
	})

	it('names gaps and wrong parents', () => {
		const { privateKey, publicKey } = keys()
		const base = unit()
		const gap = unit(2, base.result_image_sha256)
		const wrong = unit(1, HASH_B)

		expect(validateChain([
			encodeDescriptor(base, signer(privateKey)),
			encodeDescriptor(gap, signer(privateKey)),
		], verifier(publicKey))).toMatchObject({
			valid: false,
			breakIndex: 1,
			reason: 'descriptor sequence has a gap',
		})
		expect(validateChain([
			encodeDescriptor(base, signer(privateKey)),
			encodeDescriptor(wrong, signer(privateKey)),
		], verifier(publicKey))).toEqual({
			valid: false,
			breakIndex: 1,
			reason: 'descriptor parent hash is wrong',
			records: [base],
		})
	})

	it('locates a broken signature and a truncated tail', () => {
		const { privateKey, publicKey } = keys()
		const base = encodeDescriptor(unit(), signer(privateKey))
		const delta = encodeDescriptor(unit(1, HASH_A), signer(privateKey))
		const signatureOffset = delta.lastIndexOf('\t') + 1
		const broken = `${delta.slice(0, signatureOffset)}${delta[signatureOffset] === 'A' ? 'B' : 'A'}${delta.slice(signatureOffset + 1)}`

		expect(validateChain([base, broken], verifier(publicKey))).toMatchObject({
			valid: false,
			breakIndex: 1,
			reason: 'descriptor signature is invalid',
		})
		expect(validateChain([base, delta.slice(0, -1)], verifier(publicKey))).toMatchObject({
			valid: false,
			breakIndex: 1,
			reason: 'descriptor framing is invalid',
		})
	})
})
