import { validatePublicKey, verify } from 'runtime:crypto'

const b64 = value => Uint8Array.fromBase64(value, { alphabet: 'base64url' })
const throwsTypeError = operation => {
	try { operation() } catch (error) { return error instanceof TypeError }
	return false
}
const data = Uint8Array.from('ajo-webauthn-test-payload', value => value.charCodeAt(0))
const ec = {
	kty: 'EC', crv: 'P-256',
	x: b64('IYCar314mahOUOhjI_yNp8O94pX1g5NCtfIlDmZPdsM'),
	y: b64('0-nKXnrc7tWrxYMaRYmJHl9rfxE1QrzKx-fMe125koo')
}
const ecSignature = Uint8Array.fromHex('30450221009bd9ccf8ed9bca80a15c6665bd936c9c1f09cc67f89065862dbf19b8194ffa720220376921c6820a67c9905a7b376e9da2d5563babe60375014e1208989a5e522e8c')
console.log('1', verify(ec, data, ecSignature))
const changedEcData = data.slice()
changedEcData[0] ^= 1
console.log('2', !verify(ec, changedEcData, ecSignature))
const changedEcSignature = ecSignature.slice()
changedEcSignature[10] ^= 1
let invalidEc = false
try { invalidEc = verify(ec, data, changedEcSignature) !== true } catch { invalidEc = true }
console.log('3', invalidEc)

const rsa = {
	kty: 'RSA',
	n: b64('q0rmSs15dB03LXq4dkUdBLC4f2EKyrEkIl3ASeXn0Sf6-clUE1UbA9Ea4WEY8q19d_sCzaKuObrkp5dZfwxNBt9RYfoNFnroc3wS9A58HqW6s9KIRtwnRhwtOt9-ZiD2WUPCdPbuGHI2rxlsUNhmyTSxrIhTZdGW7sW6Z8zS5Gs8yxsKuSidkDrHJTmpgB8A05Q7rl9zvVixxcrzGbG5h69iGw2g7hEDdfG0601GBc6E1eQkMTJyc4rdzz7wZVAwBKy9nenluD9m_kCiy1aLVtmCvgDfeGeka0sPcnZiPhR24Uc092JTUb08zQ2CdeO0ygkbzsS9fi1QR7M5ZNqCSQ'),
	e: b64('AQAB')
}
const rsaSignature = Uint8Array.fromHex('a0942fcd8771edc329b60e55b3c4192b81615b4e57b821f1d9d8f52ac004909e289d4ab7aa5b7b3b513eaf524e478ab81470ebacfc2433c0fee782fea97bd6c91290d4959c8818c65e8d02f7139d852c899c65f23919cd1885ba270982d778523d8a652e721c0d5f378becab82dd056546a423ebfe83e3cbb676a9140dfdb51022c716bf0706ed634935841a28b5f7a9838d61dee4df74abe0a0ff7f80332dd11178edcdf7d66fc5fb919287d9032354b7970537746d92e904aff5f0ab491c23729fae29eb82a403a41ac18f41d3353d771c3a75708241a720e25de2819df375d3717a4684fa7600722281a6ff39f92a3059c7dcc21b9c80d1622a84dd90902c')
console.log('4', verify(rsa, data, rsaSignature))
const changedRsaData = data.slice()
changedRsaData[0] ^= 1
console.log('5', !verify(rsa, changedRsaData, rsaSignature))
const ed = { kty: 'OKP', crv: 'Ed25519', x: b64('n20H85BKEwUpC2qDFcpX7h3PJHczvWg3Vpj7n2dTyus') }
const edSignature = Uint8Array.fromHex('d2c928d7336665d98c0ca5c79b0a109f4d09119c5d774a977042591cd4e1251a53740614eb0d44d0f6854fab2431b7bc4a60ed4fd07c33e4aa31b8017486de05')
console.log('6', verify(ed, data, edSignature))
const changedEdData = data.slice()
changedEdData[0] ^= 1
console.log('7', !verify(ed, changedEdData, edSignature))
const changedEdSignature = edSignature.slice()
changedEdSignature[0] ^= 1
console.log('8', !verify(ed, data, changedEdSignature))
console.log('9', validatePublicKey(ec))
console.log('10', validatePublicKey(rsa))
console.log('11', validatePublicKey(ed))
const offCurve = { ...ec, x: ec.x.slice() }
offCurve.x[0] ^= 1
console.log('12', throwsTypeError(() => validatePublicKey(offCurve)))
console.log('13', throwsTypeError(() => validatePublicKey({ ...rsa, n: rsa.n.slice(1) })))
console.log('14', throwsTypeError(() => validatePublicKey({ ...ec, crv: 'P-384' })))
console.log('15', throwsTypeError(() => validatePublicKey({ kty: 'oct', k: b64('AA') })))
const encodedEc = { ...ec,
	x: ec.x.toBase64({ alphabet: 'base64url', omitPadding: true }),
	y: ec.y.toBase64({ alphabet: 'base64url', omitPadding: true }) }
console.log('16', validatePublicKey(encodedEc))
console.log('17', throwsTypeError(() => validatePublicKey({ ...encodedEc, x: 'not-base64url!' })))
console.log('18', throwsTypeError(() => validatePublicKey({ ...ec, d: b64('AA') })))
