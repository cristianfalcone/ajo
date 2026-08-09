(() => {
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

	globalThis.AbortController = AbortController
	globalThis.AbortSignal = AbortSignal
})()
