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
