import app from 'runtime:app'

const host = '93.184.216.34'
if (app.argv[0] === 'bad-ca') {
	try {
		await fetch(`https://${host}:18443/known.txt`)
		console.log('tls-error false')
	} catch (error) {
		console.log('tls-error', error.code === 'ETLS')
	}
} else if (app.argv[0] === 'chunked') {
	console.log('chunked', await (await fetch(`http://${host}:18946/`)).text())
} else {
	console.log('tls', (await (await fetch(`https://${host}:18443/known.txt`)).text()).trim())
}
