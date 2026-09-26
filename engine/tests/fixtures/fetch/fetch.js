import { serve } from 'runtime:http'

const host = '93.184.216.34'
const base = `http://${host}:18930`
const server = serve({ host, port: 18930 }, async request => {
	if (request.path === '/text') return {
		headers: { 'x-pair': ['one', 'two'] }, body: 'hello'
	}
	if (request.path === '/json') return {
		headers: { 'content-type': 'application/json' }, body: '{"answer":42}'
	}
	if (request.path === '/bytes') return { body: new Uint8Array([65, 66, 67]) }
	if (request.path === '/echo') return {
		headers: { 'x-method': request.method, 'x-value': request.headers['x-value'] },
		body: await request.body(1024)
	}
	if (request.path === '/ctecho') return { body: request.headers['content-type'] ?? 'NONE' }
	if (request.path === '/delay') {
		await new Promise(resolve => setTimeout(resolve, 200))
		return { body: 'late' }
	}
	if (request.path === '/a') return { status: 302, headers: { location: '/b' } }
	if (request.path === '/b-relative') return { status: 302, headers: { location: 'b' } }
	if (request.path === '/b') return { body: 'redirected' }
	if (request.path === '/post') return { status: 303, headers: { location: '/target' } }
	if (request.path === '/target') return { body: request.method }
	if (request.path === '/keep-content-type') return { status: 303, headers: { location: '/ctecho' } }
	if (request.path === '/private') return { status: 302, headers: { location: 'http://127.0.0.1:18930/text' } }
	if (request.path === '/big') return { body: 'x'.repeat(64) }
	return { status: 404, body: 'missing' }
})

const text = await fetch(`${base}/text`)
console.log('1', text.status === 200, text.ok, text.headers.get('X-Pair') === 'one, two',
	await text.text() === 'hello')
const json = await fetch(`${base}/json`)
console.log('2', (await json.json()).answer === 42)
const bytes = new Uint8Array(await (await fetch(`${base}/bytes`)).arrayBuffer())
console.log('3', bytes.length === 3, bytes[0] === 65, bytes[2] === 67)
const echo = await fetch(`${base}/echo`, { method: 'post', headers: { 'X-Value': 'seen' }, body: 'payload' })
console.log('4', echo.headers.get('x-method') === 'POST', echo.headers.get('X-Value') === 'seen',
	await echo.text() === 'payload')
const followed = await fetch(`${base}/a`)
console.log('5', followed.url === `${base}/b`, followed.redirected, await followed.text() === 'redirected')
const changed = await fetch(`${base}/post`, { method: 'POST', body: 'discarded' })
console.log('6', changed.redirected, await changed.text() === 'GET')
const manual = await fetch(`${base}/a`, { redirect: 'manual' })
console.log('7', manual.status === 302, manual.headers.get('location') === '/b', !manual.redirected)
try {
	await fetch(`${base}/delay`, { signal: AbortSignal.timeout(50) })
	console.log('8 false')
} catch (error) {
	console.log('8', error.name === 'TimeoutError')
}
try {
	await fetch(`${base}/text`, { signal: AbortSignal.abort('already') })
	console.log('9 false')
} catch (error) {
	console.log('9', error === 'already')
}
try {
	await fetch(`${base}/big`, { maxBody: 8 })
	console.log('10 false')
} catch (error) {
	console.log('10', error.code === 'EBODYLIMIT')
}
try {
	await fetch('http://127.0.0.1:18999/', { connectTimeoutMs: 100 })
	console.log('11 false false')
} catch (error) {
	console.log('11', error.code === 'ECONNECT', error.message.includes('not global unicast'))
}
const headers = new Headers({ Mixed: 'one' })
headers.append('MIXED', 'two')
console.log('12', headers.has('mixed'), headers.get('mIxEd') === 'one, two', [...headers].length === 1)
const used = await fetch(`${base}/text`)
await used.text()
let second = false
try { await used.arrayBuffer() } catch (error) { second = error instanceof TypeError }
console.log('13', used.bodyUsed, second)
const relative = await fetch(`${base}/b-relative`)
console.log('14', relative.url === `${base}/b`, relative.redirected, await relative.text() === 'redirected')
try {
	await fetch('http://169.254.169.254/latest/meta-data/', { connectTimeoutMs: 100 })
	console.log('15 false false')
} catch (error) {
	console.log('15', error.code === 'ECONNECT', error.message.includes('not global unicast'))
}
try {
	await fetch(`${base}/private`)
	console.log('16 false false')
} catch (error) {
	console.log('16', error.code === 'ECONNECT', error.message.includes('not global unicast'))
}
let reservedRejected = true
let reservedNamed = true
for (const name of ['Host', 'Content-Length', 'Transfer-Encoding', 'Connection',
	'Proxy-Connection', 'Keep-Alive', 'Proxy-Authenticate', 'Proxy-Authorization',
	'TE', 'Trailer', 'Upgrade', 'Expect', 'Accept-Encoding']) {
	try {
		await fetch(`${base}/text`, { headers: { [name]: 'forbidden' } })
		reservedRejected = false
	} catch (error) {
		reservedRejected = reservedRejected && error instanceof TypeError
		reservedNamed = reservedNamed &&
			error.message.toLowerCase().includes(`reserved: ${name.toLowerCase()}`)
	}
}
console.log('17', reservedRejected, reservedNamed)
try {
	await fetch('http://[::1]:18999/', { connectTimeoutMs: 100 })
	console.log('18 false false')
} catch (error) {
	console.log('18', error.code === 'ECONNECT', error.message.includes('not global unicast'))
}
try {
	await fetch('http://[::ffff:7f00:1]:18999/', { connectTimeoutMs: 100 })
	console.log('19 false false')
} catch (error) {
	console.log('19', error.code === 'ECONNECT', error.message.includes('not global unicast'))
}

let forbidden = false
try {
	await fetch(`${base}/text`, { method: 'CONNECT' })
} catch (error) { forbidden = error instanceof TypeError && error.message.includes('Forbidden') }
const nullBody = await fetch(`${base}/text`, { body: null })
const ctEcho = await fetch(`${base}/ctecho`, { method: 'POST', body: 'plain' })
console.log('20', forbidden, nullBody.ok, (await ctEcho.text()) === 'text/plain;charset=UTF-8')
let expired = false
try {
	await fetch(`${base}/delay`, { timeoutMs: 40 })
} catch (error) { expired = error.code === 'ETIMEDOUT' && error.message.includes('timed out') }
console.log('21', expired)

const preserved = await fetch(`${base}/keep-content-type`, {
	headers: { 'content-type': 'application/manual' }
})
const preservedType = await preserved.text()
const manualType = 'application/manual'
console.log('22', preserved.redirected,
	preservedType.length > 0 && manualType.length > 0 && preservedType === manualType)

const realSetTimeout = globalThis.setTimeout
globalThis.setTimeout = () => 0
let protectedDeadline = false
try {
	await fetch(`${base}/delay`, { timeoutMs: 40 })
} catch (error) {
	protectedDeadline = error.code === 'ETIMEDOUT' && error.message.includes('timed out')
} finally {
	globalThis.setTimeout = realSetTimeout
}
console.log('23', protectedDeadline)

const replacement = new Headers({ x: 'old' })
let invalidReplacement = false
try { replacement.set('x', 'bad\r\nvalue') } catch (error) {
	invalidReplacement = error instanceof TypeError && error.message === 'Invalid header value'
}
console.log('24', invalidReplacement, replacement.get('x') === 'old')

let nameConversions = 0
const statefulName = { toString() { return ++nameConversions === 1 ? 'x' : 'y' } }
const duplicateReplacement = new Headers([['first', 'keep'], ['x', 'one'], ['x', 'two'], ['last', 'keep']])
duplicateReplacement.set(statefulName, 'new')
console.log('25', nameConversions === 1, duplicateReplacement.get('x') === 'new',
	duplicateReplacement.get('y') === null,
	duplicateReplacement.get('first') === 'keep' && duplicateReplacement.get('last') === 'keep' &&
		[...duplicateReplacement].filter(([name]) => name === 'x').length === 1)

server.close()
