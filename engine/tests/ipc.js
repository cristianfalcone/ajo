import app from 'runtime:app'
import { writePipe } from 'runtime:ipc'

const [mode, path] = app.argv

const error = call => {
	try {
		call()
		return { name: 'none', code: 'none' }
	} catch (caught) {
		return caught
	}
}

if (mode === 'happy') {
	writePipe(path, 'hello\n')
	console.log('happy true')
} else if (mode === 'missing') {
	const caught = error(() => writePipe(path, 'retry\n'))
	console.log('missing', caught.name, caught.code)
} else if (mode === 'no-reader') {
	const caught = error(() => writePipe(path, 'retry\n'))
	console.log('no-reader', caught.name, caught.code)
} else if (mode === 'full') {
	const block = 'x'.repeat(4096)
	let caught
	for (let index = 0; index < 4096; index++) {
		caught = error(() => writePipe(path, block))
		if (caught.code !== 'none') break
	}
	console.log('full', caught.name, caught.code)
} else if (mode === 'oversized') {
	const caught = error(() => writePipe(path, 'x'.repeat(4097)))
	console.log('oversized', caught.name)
} else if (mode === 'undeclared') {
	const caught = error(() => writePipe(path, 'no\n'))
	console.log('undeclared', caught.name, caught.message.includes('not declared'))
} else {
	throw new Error(`unknown mode ${mode}`)
}
