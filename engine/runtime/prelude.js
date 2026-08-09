(() => {
	const natives = globalThis.__ajo
	delete globalThis.__ajo
	const token = {}
	const signals = new WeakMap()
	const controllers = new WeakMap()

	const namedError = (name, message) => {
		const error = new Error(message)
		error.name = name
		return error
	}
	const abortError = () => namedError('AbortError', 'This operation was aborted')
	const timeoutError = () => namedError('TimeoutError', 'The operation timed out')
	const state = signal => {
		const value = signals.get(signal)
		if (!value) throw new TypeError('Illegal invocation')
		return value
	}
	const remove = (value, listener) => {
		listener.active = false
		const index = value.listeners.indexOf(listener)
		if (index >= 0) value.listeners.splice(index, 1)
	}
	const call = (callback, signal, event) => {
		try {
			callback.call(signal, event)
		} catch (error) {
			console.error(error)
		}
	}
	const abort = (signal, reason) => {
		const value = state(signal)
		if (value.aborted) return
		value.aborted = true
		value.reason = reason
		const event = Object.freeze({ type: 'abort', target: signal, currentTarget: signal })
		for (const listener of value.listeners.slice()) {
			if (!listener.active) continue
			if (listener.once) remove(value, listener)
			call(listener.callback, signal, event)
		}
		if (value.onabort) call(value.onabort, signal, event)
	}

	class AbortSignal {
		constructor(secret) {
			if (secret !== token) throw new TypeError('Illegal constructor')
			signals.set(this, { aborted: false, reason: undefined, listeners: [], onabort: null })
		}
		get aborted() { return state(this).aborted }
		get reason() { return state(this).reason }
		get onabort() { return state(this).onabort }
		set onabort(callback) { state(this).onabort = typeof callback === 'function' ? callback : null }
		throwIfAborted() {
			const value = state(this)
			if (value.aborted) throw value.reason
		}
		addEventListener(type, callback, options) {
			if (type !== 'abort' || typeof callback !== 'function') return
			const value = state(this)
			if (value.aborted) return
			if (value.listeners.some(listener => listener.active && listener.callback === callback)) return
			value.listeners.push({ callback, once: Boolean(options && options.once), active: true })
		}
		removeEventListener(type, callback) {
			if (type !== 'abort') return
			const value = state(this)
			const listener = value.listeners.find(item => item.active && item.callback === callback)
			if (listener) remove(value, listener)
		}
		static abort(reason = abortError()) {
			const controller = new AbortController()
			controller.abort(reason)
			return controller.signal
		}
		static timeout(milliseconds) {
			milliseconds = Number(milliseconds)
			if (!Number.isFinite(milliseconds) || milliseconds < 0 ||
				milliseconds > Number.MAX_SAFE_INTEGER) throw new RangeError('Invalid timeout')
			const controller = new AbortController()
			setTimeout(() => controller.abort(timeoutError()), Math.trunc(milliseconds))
			return controller.signal
		}
		static any(iterable) {
			const inputs = Array.from(iterable)
			for (const input of inputs)
				if (!signals.has(input)) throw new TypeError('Expected an AbortSignal')
			const controller = new AbortController()
			for (const input of inputs) {
				if (input.aborted) {
					controller.abort(input.reason)
					return controller.signal
				}
			}
			const subscriptions = []
			const finish = input => {
				for (const [signal, listener] of subscriptions)
					signal.removeEventListener('abort', listener)
				controller.abort(input.reason)
			}
			for (const input of inputs) {
				const listener = () => finish(input)
				subscriptions.push([input, listener])
				input.addEventListener('abort', listener, { once: true })
			}
			return controller.signal
		}
	}

	class AbortController {
		constructor() { controllers.set(this, new AbortSignal(token)) }
		get signal() {
			const signal = controllers.get(this)
			if (!signal) throw new TypeError('Illegal invocation')
			return signal
		}
		abort(reason = abortError()) { abort(this.signal, reason) }
	}

	const headerStates = new WeakMap()
	const responses = new WeakMap()
	const headerName = name => {
		name = String(name).toLowerCase()
		if (!name || /[()<>@,;:\\"/\[\]?={}\s\x00-\x1f\x7f]/.test(name))
			throw new TypeError('Invalid header name')
		return name
	}
	const headerValue = value => {
		value = String(value)
		if (/[\r\n]/.test(value)) throw new TypeError('Invalid header value')
		return value
	}
	const headerState = value => {
		const pairs = headerStates.get(value)
		if (!pairs) throw new TypeError('Illegal invocation')
		return pairs
	}
	class Headers {
		constructor(init = []) {
			const pairs = []
			headerStates.set(this, pairs)
			if (headerStates.has(init)) init = headerState(init)
			if (Array.isArray(init)) {
				for (const pair of init) {
					if (!Array.isArray(pair) || pair.length !== 2)
						throw new TypeError('Headers require pairs')
					pairs.push([headerName(pair[0]), headerValue(pair[1])])
				}
			} else if (init && typeof init === 'object') {
				for (const [name, value] of Object.entries(init))
					pairs.push([headerName(name), headerValue(value)])
			} else throw new TypeError('Invalid Headers initializer')
		}
		get(name) {
			name = headerName(name)
			const values = headerState(this).filter(pair => pair[0] === name).map(pair => pair[1])
			return values.length ? values.join(', ') : null
		}
		has(name) { return this.get(name) !== null }
		set(name, value) { this.delete(name); this.append(name, value) }
		append(name, value) { headerState(this).push([headerName(name), headerValue(value)]) }
		delete(name) {
			name = headerName(name)
			const pairs = headerState(this)
			for (let index = pairs.length - 1; index >= 0; index--)
				if (pairs[index][0] === name) pairs.splice(index, 1)
		}
		forEach(callback, thisArg) {
			if (typeof callback !== 'function') throw new TypeError('Callback must be callable')
			for (const [name, value] of this.entries()) callback.call(thisArg, value, name, this)
		}
		*entries() {
			const seen = new Set()
			for (const [name] of headerState(this))
				if (!seen.has(name)) { seen.add(name); yield [name, this.get(name)] }
		}
		*keys() { for (const [name] of this.entries()) yield name }
		*values() { for (const [, value] of this.entries()) yield value }
		[Symbol.iterator]() { return this.entries() }
	}

	let net
	const load = () => net ??= import('runtime:net').then(m => (net = m))
	const responseState = value => {
		const data = responses.get(value)
		if (!data) throw new TypeError('Illegal invocation')
		return data
	}
	const takeBody = response => {
		const data = responseState(response)
		if (data.used) throw new TypeError('Body is already used')
		data.used = true
		return data.body
	}
	class Response {
		constructor(secret, data) {
			if (secret !== token) throw new TypeError('Illegal constructor')
			responses.set(this, { ...data, used: false })
		}
		get status() { return responseState(this).status }
		get statusText() { return responseState(this).reason }
		get ok() { const status = this.status; return status >= 200 && status <= 299 }
		get url() { return responseState(this).url }
		get redirected() { return responseState(this).redirected }
		get headers() { return responseState(this).headers }
		get bodyUsed() { return responseState(this).used }
		async arrayBuffer() {
			const bytes = takeBody(this)
			return bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength)
		}
		async text() {
			return natives.decodeUtf8(takeBody(this))
		}
		async json() { return JSON.parse(await this.text()) }
	}

	const parseUrl = url => {
		if (typeof url !== 'string') throw new TypeError('fetch URL must be a string')
		const match = /^(https?):\/\/([^/?#]+)(\/[^#]*|\?[^#]*)?$/i.exec(url)
		if (!match || /\s/.test(url)) throw new TypeError('Invalid HTTP URL')
		const scheme = match[1].toLowerCase()
		let authority = match[2]
		if (authority.includes('@')) throw new TypeError('URL credentials are not allowed')
		let host, explicit = '', suffix = ''
		if (authority[0] === '[') {
			const end = authority.indexOf(']')
			if (end < 2) throw new TypeError('Invalid URL host')
			host = authority.slice(1, end).toLowerCase()
			suffix = authority.slice(end + 1)
			if (suffix && suffix[0] !== ':') throw new TypeError('Invalid URL port')
			explicit = suffix ? suffix.slice(1) : ''
			if (suffix && !explicit) throw new TypeError('Invalid URL port')
			authority = `[${host}]`
		} else {
			const colon = authority.lastIndexOf(':')
			if (colon >= 0) {
				if (authority.indexOf(':') !== colon) throw new TypeError('IPv6 hosts require brackets')
				explicit = authority.slice(colon + 1)
				if (!explicit) throw new TypeError('Invalid URL port')
				authority = authority.slice(0, colon)
			}
			host = authority.toLowerCase()
			authority = host
		}
		if (!host) throw new TypeError('Invalid URL host')
		if (explicit && !/^\d+$/.test(explicit)) throw new TypeError('Invalid URL port')
		const port = explicit ? Number(explicit) : scheme === 'https' ? 443 : 80
		if (!Number.isInteger(port) || port < 1 || port > 65535) throw new TypeError('Invalid URL port')
		if (explicit) authority += `:${port}`
		let path = match[3] || '/'
		if (path[0] === '?') path = `/${path}`
		const origin = `${scheme}://${authority}`
		return { scheme, host, port, path, origin, key: `${scheme}://${host}:${port}`, url: origin + path }
	}
	const redirectUrl = (location, current) => {
		if (/^https?:\/\//i.test(location)) return parseUrl(location)
		if (location.startsWith('//')) return parseUrl(`${current.scheme}:${location}`)
		if (location.startsWith('/')) return parseUrl(current.origin + location)
		const error = new TypeError('Relative redirect URL is unsupported')
		error.code = 'EPROTO'
		throw error
	}
	const fetch = async (url, init = {}) => {
		if (!init || typeof init !== 'object' || Array.isArray(init))
			throw new TypeError('fetch init must be an object')
		let current = parseUrl(url)
		if (init.method !== undefined && typeof init.method !== 'string')
			throw new TypeError('method must be a string')
		let method = (init.method ?? 'GET').toUpperCase()
		const headers = new Headers(init.headers === undefined ? [] : init.headers)
		let body = init.body
		if (body !== undefined && typeof body !== 'string' && !(body instanceof Uint8Array))
			throw new TypeError('body must be a string or Uint8Array')
		if (body !== undefined && (method === 'GET' || method === 'HEAD'))
			throw new TypeError('GET and HEAD cannot have a body')
		const signal = init.signal
		if (signal !== undefined && !signals.has(signal)) throw new TypeError('signal must be an AbortSignal')
		const redirect = init.redirect ?? 'follow'
		if (!['follow', 'error', 'manual'].includes(redirect)) throw new TypeError('Invalid redirect mode')
		if (!headers.has('user-agent')) headers.set('user-agent', 'ajo')
		if (!headers.has('accept')) headers.set('accept', '*/*')
		let hops = 0
		for (;;) {
			if (signal?.aborted) throw signal.reason
			const module = await load()
			if (signal?.aborted) throw signal.reason
			const transport = module.request({ host: current.host, port: current.port,
				tls: current.scheme === 'https', method, path: current.path,
				headers: headerState(headers).map(pair => pair.slice()), body,
				maxBody: init.maxBody, connectTimeoutMs: init.connectTimeoutMs })
			const cancel = () => transport.abort()
			if (signal) signal.addEventListener('abort', cancel, { once: true })
			let raw
			try {
				raw = await transport.promise
			} catch (error) {
				if (error?.name === 'AbortError' && signal?.aborted) throw signal.reason
				throw error
			} finally {
				if (signal) signal.removeEventListener('abort', cancel)
			}
			const responseHeaders = new Headers(raw.headers)
			const isRedirect = [301, 302, 303, 307, 308].includes(raw.status)
			const location = isRedirect && responseHeaders.get('location')
			if (!location || redirect === 'manual') return new Response(token, { ...raw,
				headers: responseHeaders, url: current.url, redirected: hops > 0 })
			if (redirect === 'error') throw new TypeError('Redirect is not allowed')
			if (hops === 5) throw new TypeError('Too many redirects')
			const next = redirectUrl(location, current)
			if (raw.status === 303 || ((raw.status === 301 || raw.status === 302) && method === 'POST')) {
				method = 'GET'; body = undefined; headers.delete('content-length')
			}
			if (next.key !== current.key) {
				headers.delete('authorization'); headers.delete('cookie')
			}
			current = next; hops++
		}
	}

	globalThis.AbortController = AbortController
	globalThis.AbortSignal = AbortSignal
	globalThis.fetch = fetch
	globalThis.Headers = Headers
	globalThis.Response = Response
})()
