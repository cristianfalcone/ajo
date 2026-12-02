import app from 'runtime:app'
import {
	ageEncryptFile, createHash, generateKeyPair, hmacSha256,
	randomBytes, randomUUID, sha256, sign, timingSafeEqual, verify
} from 'runtime:crypto'
import * as cryptoModule from 'runtime:crypto'
import { readBytes, sha256File, stat } from 'runtime:fs'

const emptyHash = 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855'
const abcHash = 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad'
console.log('1', sha256('').toHex() === emptyHash)
console.log('2', sha256('abc').toHex() === abcHash)

const key = Uint8Array.fromHex('0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b')
const hmac = 'b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7'
console.log('3', hmacSha256(key, 'Hi There').toHex() === hmac)

const first = randomBytes(32)
const second = randomBytes(32)
console.log('4', first.length === 32, second.length === 32, !timingSafeEqual(first, second))
const uuid = randomUUID()
const variant = uuid[19]
console.log('5', uuid.length === 36 && uuid[8] === '-' && uuid[13] === '-' && uuid[18] === '-' && uuid[23] === '-', uuid[14] === '4', variant >= '8' && variant <= 'b')

const bytes = Uint8Array.fromHex('010203')
const mismatch = () => { try { timingSafeEqual(bytes, new Uint8Array(2)); return false } catch (error) { return error instanceof RangeError && error.message.includes('equal-length') } }
console.log('6', timingSafeEqual(bytes, Uint8Array.fromHex('010203')), !timingSafeEqual(bytes, Uint8Array.fromHex('010204')), mismatch())
console.log('7', createHash('sha256').update('a').update(Uint8Array.fromHex('6263')).digest().toHex() === abcHash)
// RFC 4231 case 6: a key longer than the block is hashed first.
const longKey = new Uint8Array(131).fill(0xaa)
const longHmac = '60e431591ee0b67f0d8a26aacbf5b77f8e0bc6213728c5140546040f0ee37f54'
console.log('8', hmacSha256(longKey, 'Test Using Larger Than Block-Size Key - Hash Key First').toHex() === longHmac,
	!('createHmac' in cryptoModule))

const rejects = (call, fragment) => {
	try {
		call()
		return false
	} catch (error) {
		return error instanceof Error && error.message.includes(fragment)
	}
}

const [root, outside, chunkBytesText] = app.argv
const chunkBytes = Number(chunkBytesText)
const recipient = 'age1zvkyg2lqzraa2lnjvqej32nkuu0ues2s82hzrye869xeexvn73equnujwj'
const input = (name) => `${root}/${name}`
const output = (name) => `${root}/${name}.age`

for (const name of ['empty', 'short', 'boundary', 'multi']) {
	ageEncryptFile(recipient, input(name), output(name))
}

const header = new TextDecoder().decode(readBytes(output('empty'), 0, 168))
const lines = header.split('\n')
const base64 = /^[A-Za-z0-9+/]{43}$/
const multiBytes = stat(input('multi')).size
console.log('9',
	lines.length === 5 && lines[0] === 'age-encryption.org/v1' && lines[4] === '',
	lines[1].startsWith('-> X25519 ') && base64.test(lines[1].slice(10)),
	base64.test(lines[2]) && lines[3].startsWith('--- ') && base64.test(lines[3].slice(4)),
)
console.log('10',
	stat(output('empty')).size === 200,
	stat(output('short')).size === 231,
	stat(output('boundary')).size === 168 + 16 + chunkBytes + 16,
	stat(output('multi')).size === 168 + 16 + multiBytes + Math.ceil(multiBytes / chunkBytes) * 16,
)
console.log('11',
	rejects(() => ageEncryptFile('not-an-age-recipient', input('short'), output('bad')), 'canonical'),
	rejects(() => ageEncryptFile(`AGE1${recipient.slice(4)}`, input('short'), output('mixed')), 'canonical'),
	rejects(() => ageEncryptFile(recipient, `${outside}/secret`, output('outside-input')), 'outside declared roots'),
	rejects(() => ageEncryptFile(recipient, input('short'), `${outside}/outside.age`), 'outside declared roots'),
	rejects(() => ageEncryptFile(recipient, input('short'), output('empty')), 'cannot create age output'),
)
console.log('12', sha256File(input('empty')).length === 64 && sha256File(output('empty')).length === 64)

const message = Uint8Array.fromHex('616a6f2d6261636b7570')
const pair = generateKeyPair()
const signature = sign(pair.privateKey, message)
console.log('13',
	pair.publicKey.kty === 'OKP' && pair.publicKey.crv === 'Ed25519' && pair.publicKey.x.length === 32,
	pair.privateKey.kty === 'OKP' && pair.privateKey.crv === 'Ed25519' && pair.privateKey.d.length === 32,
	signature.length === 64 && verify(pair.publicKey, message, signature),
)

const vectorPublic = Uint8Array.fromHex('d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a')
const vectorPrivate = {
	kty: 'OKP',
	crv: 'Ed25519',
	x: vectorPublic,
	d: Uint8Array.fromHex('9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60'),
}
const vectorSignature = sign(vectorPrivate, new Uint8Array(0))
const expectedSignature = 'e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e06522490155' +
	'5fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b'
console.log('14', vectorSignature.toHex() === expectedSignature,
	verify({ kty: 'OKP', crv: 'Ed25519', x: vectorPublic }, new Uint8Array(0), vectorSignature))

const tampered = Uint8Array.fromHex('616a6f2d6261636b7571')
const wrong = generateKeyPair()
console.log('15', !verify(pair.publicKey, tampered, signature),
	!verify(wrong.publicKey, message, signature))
console.log('16',
	rejects(() => sign({ ...vectorPrivate, d: new Uint8Array(31) }, message), '32 bytes'),
	rejects(() => sign({ ...vectorPrivate, extra: true }, message), 'unsupported shape'),
	rejects(() => sign({ ...vectorPrivate, x: new Uint8Array(32) }, message), 'does not match'),
	rejects(() => sign(pair.publicKey, message), 'unsupported shape'),
)

const oddModulus = new Uint8Array(256)
oddModulus[0] = 0x80
oddModulus[255] = 1
const evenModulus = new Uint8Array(oddModulus)
evenModulus[255] = 0
const rsa = (e, n = oddModulus) => ({ kty: 'RSA', n, e })
const rsaData = new Uint8Array(8)
const rsaSignature = new Uint8Array(256)
console.log('17',
	rejects(() => verify(rsa(Uint8Array.of(2)), rsaData, rsaSignature), 'exponent must be odd'),
	rejects(() => verify(rsa(Uint8Array.of(1)), rsaData, rsaSignature), 'exponent is too small'),
	rejects(() => verify(rsa(Uint8Array.of(1, 0, 1), evenModulus), rsaData, rsaSignature), 'modulus must be odd'),
)
console.log('18',
	rejects(() => verify({ kty: 'OKP', crv: 'Ed25519', x: vectorPublic }, new Uint8Array(8 * 1024 * 1024 + 1), vectorSignature), 'exceeds 8388608'))

// A getter that detaches the data buffer mid-import must not leave the
// verifier reading freed memory: the pointer is read after import, so a
// detached buffer surfaces as a clean catchable error, never a crash.
const detachData = new Uint8Array(32)
const detachKey = {
	kty: 'OKP', crv: 'Ed25519',
	get x() { detachData.buffer.transfer(); return vectorPublic },
}
console.log('19', rejects(() => verify(detachKey, detachData, vectorSignature), 'detached'))

const surrogateHash = '05087813392efc16fe8ff448920c6328e53af865df39419436659d9ffda90f7b'
const surrogateDigest = sha256('a\uD800b').toHex()
console.log('20', surrogateDigest.length > 0 && surrogateHash.length > 0 &&
	surrogateDigest === surrogateHash)

// String secrets are copied natively and wiped on release; outputs are unchanged.
const jefeHmac = '5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843'
const encodedSeed = 'nWGxne_9WmC6hEr0kuwsxERJxWl7MmkZcDusAxyuf2A'
let truncated = false
try { sign({ ...vectorPrivate, d: encodedSeed.slice(0, -1) }, message) } catch (error) {
	truncated = error instanceof TypeError && error.message === 'key.d must be canonical unpadded base64url'
}
console.log('21', hmacSha256('Jefe', 'what do ya want for nothing?').toHex() === jefeHmac,
	sign({ ...vectorPrivate, d: encodedSeed }, new Uint8Array(0)).toHex() === expectedSignature,
	truncated)

// Lone surrogates hash as U+FFFD in every string input, streaming included.
console.log('22', hmacSha256('k\uDC00', 'a\uD800b').toHex() === hmacSha256('k\uFFFD', 'a\uFFFDb').toHex(),
	createHash('sha256').update('a').update('\uD800b').digest().toHex() === surrogateHash)
