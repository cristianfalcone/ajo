let line = 0
const print = value => console.log(`${++line} ${value}`)
const start = performance.now()
const cancelled = setTimeout(() => print('cancelled'), 50)

clearTimeout(cancelled)
print('start')
Promise.resolve().then(() => print('microtask'))

await new Promise(resolve => {
	setTimeout(() => {
		print('timer')
		print(`now monotonic ${performance.now() >= start}`)
		Promise.resolve().then(() => print('timer microtask'))
		setTimeout(value => print(value), 0, 'nested first')
		setTimeout(() => {
			print('nested second')
			resolve()
		}, 0)
	}, 0)
})

await new Promise(resolve => {
	let count = 0
	const interval = setInterval(() => {
		print(`interval ${++count}`)
		if (count === 3) {
			clearInterval(interval)
			resolve()
		}
	}, 1)
})

print(`now later ${performance.now() >= start}`)
print('done')
