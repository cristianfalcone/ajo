import app from 'runtime:app'

if (app.argv[0] === 'bad-ca') {
	try {
		await fetch('https://localhost:18443/known.txt')
		console.log('tls-error false')
	} catch (error) {
		console.log('tls-error', error.code === 'ETLS')
	}
} else if (app.argv[0] === 'chunked') {
	console.log('chunked', await (await fetch('http://127.0.0.1:18946/')).text())
} else {
	console.log('tls', (await (await fetch('https://localhost:18443/known.txt')).text()).trim())
}
