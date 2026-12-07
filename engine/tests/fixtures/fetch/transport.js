import app from 'runtime:app'
import { serve } from 'runtime:http'

const host = '93.184.216.34'
if (app.argv[0] === 'bad-ca') {
	try {
		await fetch(`https://${host}:18443/known.txt`)
		console.log('tls-error false')
	} catch (error) {
		console.log('tls-error', error.code === 'ETLS')
	}
} else if (app.argv[0] === 'chunked') {
	try {
		console.log('chunked', await (await fetch(`http://${host}:18946/`, { maxBody: 16 })).text())
	} catch (error) {
		console.log('chunked', error.code)
	}
} else if (app.argv[0] === 'stream-text') {
	console.log('text', await (await fetch(`http://${host}:18946/`, { stream: true })).text())
} else if (app.argv[0] === 'tls-retained') {
	const lengths = [], decoder = new TextDecoder()
	let body = ''
	try {
		const response = await fetch(`https://${host}:18444/`, { stream: true, timeoutMs: 2000 })
		for await (const chunk of response.body) {
			lengths.push(chunk.length)
			body += decoder.decode(chunk)
		}
		console.log('retained', ...lengths, body)
	} catch (error) {
		console.log('retained-error', ...lengths, error.code)
	}
} else if (app.argv[0] === 'stream' || app.argv[0] === 'tls-stream') {
	const tls = app.argv[0] === 'tls-stream'
	let response, bytes = '', chunks = 0
	try {
		response = await fetch(tls ? `https://${host}:18443/stream.bin` : `http://${host}:18946/`,
			{ stream: true, maxBody: tls ? undefined : 16 })
		let chunksAtTimer = Infinity
		if (tls) setTimeout(() => { chunksAtTimer = chunks }, 0)
		for await (const chunk of response.body) {
			if (!(chunk instanceof Uint8Array) || !chunk.length) throw new Error('expected a nonempty Uint8Array')
			chunks++
			bytes += Array.from(chunk, byte => byte.toString(16).padStart(2, '0')).join('')
		}
		if (tls && chunks < 2) throw new Error('expected multiple TLS reads')
		if (tls && chunksAtTimer >= chunks) throw new Error('expected the timer before the last TLS chunk')
		console.log('bytes', bytes)
	} catch (error) {
		if (response) console.log('body-error', bytes || '-', error.name, error.code, error.message, (await response.body.next()).done)
		else console.log('fetch-error', error.name, error.code, error.message)
	}
} else if (app.argv[0] === 'proxy') {
	// A proxy copies every upstream header, including the upstream's chunked framing.
	const server = serve({ host, port: 18947 }, async () => {
		const upstream = await fetch(`http://${host}:18946/`)
		server.close()
		return {
			status: upstream.status,
			headers: Object.fromEntries(upstream.headers),
			body: new Uint8Array(await upstream.arrayBuffer()),
		}
	})
	console.log('proxy listening')
} else {
	console.log('tls', (await (await fetch(`https://${host}:18443/known.txt`)).text()).trim())
}
