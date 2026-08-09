import { serve } from 'runtime:http'

const base = 'http://127.0.0.1:18930'
const server = serve({ host: '127.0.0.1', port: 18930 }, async request => {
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
	if (request.path === '/delay') {
		await new Promise(resolve => setTimeout(resolve, 200))
		return { body: 'late' }
	}
	if (request.path === '/a') return { status: 302, headers: { location: '/b' } }
	if (request.path === '/b-relative') return { status: 302, headers: { location: 'b' } }
	if (request.path === '/b') return { body: 'redirected' }
	if (request.path === '/post') return { status: 303, headers: { location: '/target' } }
	if (request.path === '/target') return { body: request.method }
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
	console.log('11 false')
} catch (error) {
	console.log('11', error.code === 'ECONNECT')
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

server.close()
