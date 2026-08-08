import {
	randomBytes, randomUUID, sha256, hmacSha256, timingSafeEqual,
	createHash, createHmac
} from 'runtime:crypto'

const empty = 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855'
const abc = 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad'
console.log('1', sha256('').toHex() === empty)
console.log('2', sha256('abc').toHex() === abc)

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
console.log('6', timingSafeEqual(bytes, Uint8Array.fromHex('010203')), !timingSafeEqual(bytes, Uint8Array.fromHex('010204')), !timingSafeEqual(bytes, new Uint8Array(2)))
console.log('7', createHash('sha256').update('a').update(Uint8Array.fromHex('6263')).digest().toHex() === abc)
console.log('8', createHmac('sha256', key).update('Hi ').update('There').digest().toHex() === hmac)
