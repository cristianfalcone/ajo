const promise = Promise.reject(1)
promise.catch(() => {})
console.log('ok')
