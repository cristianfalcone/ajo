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

	const encoders = new WeakMap()
	const decoders = new WeakMap()
	const encoderState = value => {
		if (!encoders.has(value)) throw new TypeError('Illegal invocation')
	}
	const decoderState = value => {
		const data = decoders.get(value)
		if (!data) throw new TypeError('Illegal invocation')
		return data
	}
	class TextEncoder {
		constructor() { encoders.set(this, true) }
		get encoding() { encoderState(this); return 'utf-8' }
		encode(input = '') { encoderState(this); return natives.encodeUtf8(String(input)) }
	}
	class TextDecoder {
		constructor(label = 'utf-8', options = {}) {
			label = String(label).trim().toLowerCase()
			if (!['utf-8', 'utf8', 'unicode-1-1-utf-8'].includes(label))
				throw new RangeError('Unsupported encoding')
			decoders.set(this, { fatal: Boolean(options.fatal), ignoreBOM: Boolean(options.ignoreBOM) })
		}
		get encoding() { decoderState(this); return 'utf-8' }
		get fatal() { return decoderState(this).fatal }
		get ignoreBOM() { return decoderState(this).ignoreBOM }
		decode(input, options = {}) {
			const data = decoderState(this)
			if (options.stream) throw new TypeError('stream decoding is not supported')
			let bytes
			if (input === undefined) bytes = new Uint8Array()
			else if (input instanceof ArrayBuffer) bytes = new Uint8Array(input)
			else if (ArrayBuffer.isView(input))
				bytes = new Uint8Array(input.buffer, input.byteOffset, input.byteLength)
			else throw new TypeError('Input must be an ArrayBuffer or view')
			const text = natives.decodeUtf8(bytes, data.fatal)
			return !data.ignoreBOM && text.charCodeAt(0) === 0xfeff ? text.slice(1) : text
		}
	}

	/* Frozen Intl profile: en-US and UTC only. DateTimeFormat.format,
	 * RelativeTimeFormat.format, and the three Date toLocale methods are the
	 * complete surface; unsupported locales, options, zones and units throw
	 * instead of approximating. */
	const intlMonths = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
		'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec']
	const intlWeekdays = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat']
	const intlFields = ['weekday', 'year', 'month', 'day', 'hour', 'minute']
	const intlValues = {
		weekday: ['short'], year: ['numeric'], month: ['short', 'numeric'],
		day: ['numeric'], hour: ['2-digit', 'numeric'], minute: ['2-digit']
	}
	const intlText = value => {
		try { return String(value) } catch (_) { return '<unprintable>' }
	}
	const intlReject = (owner, key, value) => {
		throw new RangeError(`Unsupported ${owner} option ${intlText(key)}='${intlText(value)}' in the ajo Intl profile`)
	}
	const intlKeys = options => {
		const keys = Reflect.ownKeys(options)
		for (const key in options) if (!keys.includes(key)) keys.push(key)
		return keys
	}
	const intlLocale = locales => {
		if (locales === undefined || locales === 'en-US') return
		if (Array.isArray(locales)) {
			for (const locale of locales)
				if (locale !== 'en-US')
					throw new RangeError(`Unsupported locale tag '${intlText(locale)}' in the ajo Intl profile`)
			return
		}
		throw new RangeError(`Unsupported locale tag '${intlText(locales)}' in the ajo Intl profile`)
	}
	const intlOptions = (owner, options, allowed = intlFields) => {
		if (options === undefined) return {}
		if (options === null || typeof options !== 'object')
			throw new RangeError(`Unsupported ${owner} options '${intlText(options)}' in the ajo Intl profile`)
		const result = {}
		for (const key of intlKeys(options)) {
			if (typeof key !== 'string') intlReject(owner, key, options[key])
			const value = options[key]
			if (intlFields.includes(key)) {
				if (!allowed.includes(key) || !intlValues[key].includes(value)) intlReject(owner, key, value)
			} else if (key === 'dateStyle') {
				if (value !== 'medium') intlReject(owner, key, value)
			} else if (key === 'timeStyle') {
				if (value !== 'short') intlReject(owner, key, value)
			} else intlReject(owner, key, value)
			result[key] = value
		}
		const style = result.dateStyle !== undefined ? 'dateStyle' :
			result.timeStyle !== undefined ? 'timeStyle' : null
		const field = intlFields.find(key => result[key] !== undefined)
		if (style && field)
			throw new TypeError(`${style}='${result[style]}' cannot be mixed with ${field}='${result[field]}' in the ajo Intl profile`)
		return result
	}
	const intlDate = value => {
		const date = new Date(value === undefined ? Date.now() : Number(value))
		if (!Number.isFinite(date.getTime())) throw new RangeError('Invalid time value')
		return date
	}
	const intlPad = value => String(value).padStart(2, '0')
	const intlFormatDate = (date, options) => {
		if (options.dateStyle === 'medium')
			return `${intlMonths[date.getUTCMonth()]} ${date.getUTCDate()}, ${date.getUTCFullYear()}`
		const weekday = options.weekday ? intlWeekdays[date.getUTCDay()] : ''
		const year = options.year ? String(date.getUTCFullYear()) : ''
		const day = options.day ? String(date.getUTCDate()) : ''
		let body = ''
		if (options.month === 'short') {
			body = intlMonths[date.getUTCMonth()]
			if (day) body += ` ${day}`
			if (year) body += `${day ? ', ' : ' '}${year}`
		} else if (options.month === 'numeric') {
			body = String(date.getUTCMonth() + 1)
			if (day) body += `/${day}`
			if (year) body += `/${year}`
		} else if (day && year) body = `${day}/${year}`
		else body = day || year
		return weekday && body ? `${weekday}, ${body}` : weekday || body
	}
	const intlFormatTime = (date, options) => {
		if (!options.hour) return options.minute ? intlPad(date.getUTCMinutes()) : ''
		const hours = date.getUTCHours()
		let output = String(hours % 12 || 12)
		if (options.hour === '2-digit') output = intlPad(output)
		if (options.minute) output += `:${intlPad(date.getUTCMinutes())}`
		if (options.second) output += `:${intlPad(date.getUTCSeconds())}`
		// ASCII space before AM/PM: CLDR 46 reverted the U+202F experiment and
		// ICU 78 (the differential's Node) emits U+0020; the fixtures agree.
		return `${output} ${hours < 12 ? 'AM' : 'PM'}`
	}
	const intlFormat = (value, source) => {
		const options = { ...source }
		if (options.dateStyle === 'medium')
			Object.assign(options, { year: 'numeric', month: 'short', day: 'numeric' })
		if (options.timeStyle === 'short') Object.assign(options, { hour: 'numeric', minute: '2-digit' })
		const date = intlDate(value)
		const dateText = intlFormatDate(date, options)
		const timeText = intlFormatTime(date, options)
		return dateText && timeText ? `${dateText}, ${timeText}` : dateText || timeText
	}
	function DateTimeFormat(locales, options) {
		intlLocale(locales)
		const profile = intlOptions('Intl.DateTimeFormat', options)
		if (!Reflect.ownKeys(profile).length)
			Object.assign(profile, { year: 'numeric', month: 'numeric', day: 'numeric' })
		return {
			format: value => intlFormat(value, profile),
			formatToParts() { throw new Error('Intl.DateTimeFormat.formatToParts is not in the ajo Intl profile') },
			resolvedOptions() { throw new Error('Intl.DateTimeFormat.resolvedOptions is not in the ajo Intl profile') }
		}
	}
	const intlNumber = value => {
		const rounded = Math.round(value * 1000) / 1000
		const [integer, fraction] = String(rounded).split('.')
		const grouped = integer.replace(/\B(?=(\d{3})+(?!\d))/g, ',')
		return fraction === undefined ? grouped : `${grouped}.${fraction}`
	}
	function RelativeTimeFormat(locales, options) {
		intlLocale(locales)
		if (options === undefined) options = {}
		else if (options === null || typeof options !== 'object')
			throw new RangeError(`Unsupported Intl.RelativeTimeFormat options '${intlText(options)}' in the ajo Intl profile`)
		const profile = {}
		for (const key of intlKeys(options)) {
			const value = options[key]
			if (key === 'numeric') {
				if (!['auto', 'always'].includes(value)) intlReject('Intl.RelativeTimeFormat', key, value)
			} else if (key === 'style') {
				if (value !== 'long') intlReject('Intl.RelativeTimeFormat', key, value)
			} else intlReject('Intl.RelativeTimeFormat', key, value)
			profile[key] = value
		}
		const numeric = profile.numeric ?? 'always'
		return { format(value, unit) {
			value = Number(value); unit = String(unit)
			if (!Number.isFinite(value))
				throw new RangeError(`Unsupported relative time value '${intlText(value)}' in the ajo Intl profile`)
			if (!['second', 'seconds', 'minute', 'minutes', 'hour', 'hours', 'day', 'days'].includes(unit))
				throw new RangeError(`Unsupported relative time unit '${unit}' in the ajo Intl profile`)
			unit = unit.endsWith('s') ? unit.slice(0, -1) : unit
			if (numeric === 'auto' && value === 0) {
				if (unit === 'second') return 'now'
				if (unit !== 'day') return `this ${unit}`
			}
			if (numeric === 'auto' && unit === 'day' && value >= -1 && value <= 1)
				return ['yesterday', 'today', 'tomorrow'][value + 1]
			const amount = Math.abs(value)
			const text = `${intlNumber(amount)} ${unit}${amount === 1 ? '' : 's'}`
			return value < 0 || Object.is(value, -0) ? `${text} ago` : `in ${text}`
		} }
	}
	const intlDateMethod = (name, allowed, defaults, forbiddenStyle) => function(locales, options) {
		const time = Date.prototype.getTime.call(this)
		if (!Number.isFinite(time)) return 'Invalid Date'
		intlLocale(locales)
		const profile = intlOptions(`Date.prototype.${name}`, options, allowed)
		if (profile[forbiddenStyle] !== undefined)
			throw new TypeError(`${forbiddenStyle}='${profile[forbiddenStyle]}' is not allowed by Date.prototype.${name} in the ajo Intl profile`)
		if (!Reflect.ownKeys(profile).length) Object.assign(profile, defaults)
		return intlFormat(time, profile)
	}
	Date.prototype.toLocaleDateString = intlDateMethod('toLocaleDateString',
		['weekday', 'year', 'month', 'day'], { year: 'numeric', month: 'numeric', day: 'numeric' }, 'timeStyle')
	Date.prototype.toLocaleTimeString = intlDateMethod('toLocaleTimeString',
		['hour', 'minute'], { hour: 'numeric', minute: '2-digit', second: '2-digit' }, 'dateStyle')
	Date.prototype.toLocaleString = intlDateMethod('toLocaleString', intlFields,
		{ year: 'numeric', month: 'numeric', day: 'numeric', hour: 'numeric', minute: '2-digit', second: '2-digit' })
	globalThis.Intl = Object.freeze({ DateTimeFormat, RelativeTimeFormat })

	const paramsStates = new WeakMap()
	const urls = new WeakMap()
	const paramsState = value => {
		const data = paramsStates.get(value)
		if (!data) throw new TypeError('Illegal invocation')
		return data
	}
	const hex = byte => `%${byte.toString(16).toUpperCase().padStart(2, '0')}`
	const formEncode = input => {
		let output = ''
		for (const byte of natives.encodeUtf8(String(input))) {
			if ((byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5a) ||
				(byte >= 0x61 && byte <= 0x7a) || [0x2a, 0x2d, 0x2e, 0x5f].includes(byte))
				output += String.fromCharCode(byte)
			else output += byte === 0x20 ? '+' : hex(byte)
		}
		return output
	}
	const formDecode = input => {
		const bytes = []
		for (let index = 0; index < input.length;) {
			if (input[index] === '+') { bytes.push(0x20); index++; continue }
			if (input[index] === '%' && /^[0-9a-f]{2}$/i.test(input.slice(index + 1, index + 3))) {
				bytes.push(parseInt(input.slice(index + 1, index + 3), 16)); index += 3; continue
			}
			const point = String.fromCodePoint(input.codePointAt(index))
			for (const byte of natives.encodeUtf8(point)) bytes.push(byte)
			index += point.length
		}
		return natives.decodeUtf8(new Uint8Array(bytes))
	}
	const parseParams = input => {
		const pairs = []
		if (input[0] === '?') input = input.slice(1)
		if (!input) return pairs
		for (const sequence of input.split('&')) {
			if (!sequence) continue
			const equal = sequence.indexOf('=')
			pairs.push([formDecode(equal < 0 ? sequence : sequence.slice(0, equal)),
				formDecode(equal < 0 ? '' : sequence.slice(equal + 1))])
		}
		return pairs
	}
	const serializeParams = pairs => pairs.map(pair =>
		`${formEncode(pair[0])}=${formEncode(pair[1])}`).join('&')
	const updateParams = data => {
		if (!data.url) return
		if (urls.has(data.url)) data.dirty = true
	}
	class URLSearchParams {
		constructor(init = '') {
			let pairs
			if (paramsStates.has(init)) pairs = paramsState(init).pairs.map(pair => pair.slice())
			else if (typeof init === 'string') pairs = parseParams(init)
			else if (Array.isArray(init)) pairs = init.map(pair => {
				if (!Array.isArray(pair) || pair.length !== 2)
					throw new TypeError('URLSearchParams require pairs')
				return [String(pair[0]), String(pair[1])]
			})
			else if (init && typeof init === 'object' &&
				[Object.prototype, null].includes(Object.getPrototypeOf(init)))
				pairs = Object.entries(init).map(pair => [pair[0], String(pair[1])])
			else throw new TypeError('Invalid URLSearchParams initializer')
			paramsStates.set(this, { pairs, url: null, dirty: false })
		}
		get size() { return paramsState(this).pairs.length }
		append(name, value) {
			const data = paramsState(this)
			if (arguments.length < 2) throw new TypeError('Two arguments are required')
			data.pairs.push([String(name), String(value)]); updateParams(data)
		}
		delete(name, value) {
			const data = paramsState(this)
			if (!arguments.length) throw new TypeError('One argument is required')
			name = String(name)
			const exact = arguments.length > 1; if (exact) value = String(value)
			for (let index = data.pairs.length - 1; index >= 0; index--)
				if (data.pairs[index][0] === name && (!exact || data.pairs[index][1] === value))
					data.pairs.splice(index, 1)
			updateParams(data)
		}
		get(name) {
			const data = paramsState(this)
			if (!arguments.length) throw new TypeError('One argument is required')
			name = String(name)
			const pair = data.pairs.find(item => item[0] === name)
			return pair ? pair[1] : null
		}
		getAll(name) {
			const data = paramsState(this)
			if (!arguments.length) throw new TypeError('One argument is required')
			name = String(name)
			return data.pairs.filter(pair => pair[0] === name).map(pair => pair[1])
		}
		has(name, value) {
			const data = paramsState(this)
			if (!arguments.length) throw new TypeError('One argument is required')
			name = String(name)
			const exact = arguments.length > 1; if (exact) value = String(value)
			return data.pairs.some(pair => pair[0] === name && (!exact || pair[1] === value))
		}
		set(name, value) {
			const data = paramsState(this)
			if (arguments.length < 2) throw new TypeError('Two arguments are required')
			name = String(name); value = String(value)
			const first = data.pairs.findIndex(pair => pair[0] === name)
			if (first < 0) data.pairs.push([name, value])
			else {
				data.pairs[first][1] = value
				for (let index = data.pairs.length - 1; index > first; index--)
					if (data.pairs[index][0] === name) data.pairs.splice(index, 1)
			}
			updateParams(data)
		}
		sort() {
			const data = paramsState(this)
			data.pairs.sort((left, right) => left[0] < right[0] ? -1 : left[0] > right[0] ? 1 : 0)
			updateParams(data)
		}
		forEach(callback, thisArg) {
			const pairs = paramsState(this).pairs
			if (typeof callback !== 'function') throw new TypeError('Callback must be callable')
			for (let index = 0; index < pairs.length; index++)
				callback.call(thisArg, pairs[index][1], pairs[index][0], this)
		}
		*entries() { for (const pair of paramsState(this).pairs) yield pair.slice() }
		*keys() { for (const pair of paramsState(this).pairs) yield pair[0] }
		*values() { for (const pair of paramsState(this).pairs) yield pair[1] }
		[Symbol.iterator]() { paramsState(this); return this.entries() }
		toString() { return serializeParams(paramsState(this).pairs) }
	}

	// URL percent-encode sets: query adds space, C0/non-ASCII, " # < > and ';
	// path additionally adds ? ^ ` { }; fragment uses space, C0/non-ASCII, " < > `.
	const urlEncode = (input, component) => {
		let output = ''
		for (const byte of natives.encodeUtf8(String(input))) {
			const common = byte <= 0x20 || byte > 0x7e || byte === 0x22 || byte === 0x3c || byte === 0x3e
			const encode = common || (component === 'query' && (byte === 0x23 || byte === 0x27)) ||
				(component === 'path' && [0x23, 0x3f, 0x5e, 0x60, 0x7b, 0x7d].includes(byte)) ||
				(component === 'fragment' && byte === 0x60)
			output += encode ? hex(byte) : String.fromCharCode(byte)
		}
		return output
	}
	const dotSegment = segment => {
		segment = segment.toLowerCase()
		if (segment === '.' || segment === '%2e') return 1
		return ['..', '.%2e', '%2e.', '%2e%2e'].includes(segment) ? 2 : 0
	}
	const normalizePath = path => {
		const trailing = path.endsWith('/') || dotSegment(path.slice(path.lastIndexOf('/') + 1))
		const output = []
		for (const segment of path.split('/')) {
			const dots = dotSegment(segment)
			if (dots === 1) continue
			if (dots === 2) {
				if (output.length > 1) output.pop()
				continue
			}
			output.push(segment)
		}
		if (output[0] !== '') output.unshift('')
		if (trailing && output[output.length - 1] !== '') output.push('')
		return output.join('/') || '/'
	}
	const ipv6Host = host => {
		if (!/^[0-9a-f:]+$/i.test(host) || (host.match(/::/g) || []).length > 1) return null
		const halves = host.split('::')
		const groups = halves.flatMap(half => half ? half.split(':') : [])
		if (groups.some(group => !/^[0-9a-f]{1,4}$/i.test(group)) ||
			(halves.length === 2 ? groups.length >= 8 : groups.length !== 8)) return null
		if (halves.length === 2) groups.splice(halves[0] ? halves[0].split(':').length : 0, 0,
			...Array(8 - groups.length).fill('0'))
		const fields = groups.map(group => parseInt(group, 16).toString(16))
		let best = -1, length = 1
		for (let start = 0; start < fields.length;) {
			if (fields[start] !== '0') { start++; continue }
			let end = start + 1; while (end < fields.length && fields[end] === '0') end++
			if (end - start > length) { best = start; length = end - start }
			start = end
		}
		return best < 0 ? fields.join(':') :
			`${fields.slice(0, best).join(':')}::${fields.slice(best + length).join(':')}`
	}
	const parseAuthority = (authority, protocol) => {
		if (authority.includes('@')) throw new TypeError('URL credentials are not allowed')
		if (/[^\x00-\x7f]/.test(authority)) throw new TypeError('Non-ASCII URL host is not supported')
		let hostname, portText = null
		if (authority[0] === '[') {
			const end = authority.indexOf(']')
			const address = end < 0 ? null : ipv6Host(authority.slice(1, end))
			if (!address) throw new TypeError('Invalid URL host')
			hostname = `[${address}]`
			const suffix = authority.slice(end + 1)
			if (suffix) { if (suffix[0] !== ':') throw new TypeError('Invalid URL host'); portText = suffix.slice(1) }
		} else {
			const colon = authority.lastIndexOf(':')
			if (colon >= 0) {
				if (authority.indexOf(':') !== colon) throw new TypeError('IPv6 hosts require brackets')
				portText = authority.slice(colon + 1); authority = authority.slice(0, colon)
			}
			hostname = authority.toLowerCase()
			if (!hostname || !/^[a-z0-9._~-]+$/i.test(hostname)) throw new TypeError('Invalid URL host')
			const address = hostname.endsWith('.') ? hostname.slice(0, -1) : hostname
			if (/(^|\.)\d+$/.test(address)) {
				const fields = address.split('.')
				if (fields.length !== 4 || fields.some(field => !/^\d+$/.test(field) ||
					(field.length > 1 && field[0] === '0') || Number(field) > 255))
					throw new TypeError('Non-canonical IPv4 host is not supported')
				hostname = fields.join('.')
			}
		}
		let port = null
		if (portText !== null) {
			if (!/^\d+$/.test(portText)) throw new TypeError('Invalid URL port')
			const number = Number(portText)
			if (!Number.isInteger(number) || number < 1 || number > 65535) throw new TypeError('Invalid URL port')
			port = number === (protocol === 'https:' ? 443 : 80) ? '' : String(number)
		}
		return { hostname, port, hasPort: portText !== null }
	}
	const splitReference = input => {
		let fragment = null, query = null
		const hash = input.indexOf('#')
		if (hash >= 0) { fragment = input.slice(hash + 1); input = input.slice(0, hash) }
		const question = input.indexOf('?')
		if (question >= 0) { query = input.slice(question + 1); input = input.slice(0, question) }
		return { path: input, query, fragment }
	}
	/* WHATWG: strip leading/trailing C0 controls and space, then remove every
	   ASCII tab, LF and CR anywhere. Without it our output differs byte for
	   byte from every reference on the same input. */
	const preprocessUrl = input => input.replace(/^[\x00-\x20]+|[\x00-\x20]+$/g, '').replace(/[\t\n\r]/g, '')
	const parseAbsoluteUrl = rawInput => {
		const input = preprocessUrl(rawInput)
		const match = /^([a-z][a-z0-9+.-]*):/i.exec(input)
		if (!match) throw new TypeError('Invalid URL')
		const protocol = `${match[1].toLowerCase()}:`
		if (protocol !== 'http:' && protocol !== 'https:') throw new TypeError('Unsupported URL scheme')
		let rest = input.slice(match[0].length)
		if (!rest.startsWith('//')) throw new TypeError('Invalid HTTP URL')
		rest = rest.slice(2)
		const end = rest.search(/[/?#]/)
		const authority = end < 0 ? rest : rest.slice(0, end)
		rest = end < 0 ? '' : rest.slice(end)
		const host = parseAuthority(authority, protocol)
		const reference = splitReference(rest)
		if (reference.path.includes('\\')) throw new TypeError('Invalid URL path')
		return { protocol, hostname: host.hostname, port: host.port ?? '',
			pathname: urlEncode(normalizePath(reference.path || '/'), 'path'),
			query: reference.query === null ? null : urlEncode(reference.query, 'query'),
			fragment: reference.fragment === null ? null : urlEncode(reference.fragment, 'fragment') }
	}
	const urlQuery = data => {
		const params = paramsState(data.params)
		if (params.dirty) {
			data.query = params.pairs.length ? serializeParams(params.pairs) : null
			params.dirty = false
		}
		return data.query
	}
	const copyUrl = data => ({ protocol: data.protocol, hostname: data.hostname, port: data.port,
		pathname: data.pathname, query: urlQuery(data), fragment: data.fragment })
	const parseUrlInput = (rawInput, base) => {
		const input = preprocessUrl(rawInput)
		const data = base === token || base === undefined ? null :
			urls.has(base) ? copyUrl(urls.get(base)) : parseAbsoluteUrl(String(base))
		if (/^[a-z][a-z0-9+.-]*:/i.test(input)) return parseAbsoluteUrl(input)
		if (!data) throw new TypeError('Relative URL requires a base')
		if (input.startsWith('//')) return parseAbsoluteUrl(`${data.protocol}${input}`)
		const reference = splitReference(input)
		if (reference.path.includes('\\')) throw new TypeError('Invalid URL path')
		if (reference.path) {
			const path = reference.path[0] === '/' ? reference.path :
				`${data.pathname.slice(0, data.pathname.lastIndexOf('/') + 1)}${reference.path}`
			data.pathname = urlEncode(normalizePath(path), 'path')
			data.query = reference.query === null ? null : urlEncode(reference.query, 'query')
		} else if (reference.query !== null) data.query = urlEncode(reference.query, 'query')
		data.fragment = reference.fragment === null ? null : urlEncode(reference.fragment, 'fragment')
		return data
	}
	const urlState = value => {
		const data = urls.get(value)
		if (!data) throw new TypeError('Illegal invocation')
		return data
	}
	const resetParams = (params, query) => {
		const data = paramsState(params)
		data.pairs.splice(0, data.pairs.length, ...parseParams(query ?? ''))
		data.dirty = false
	}
	class URL {
		constructor(input, base) {
			if (!arguments.length) throw new TypeError('URL input is required')
			const data = parseUrlInput(String(input), arguments.length > 1 ? base : token)
			const params = new URLSearchParams(data.query ?? '')
			urls.set(this, { ...data, params })
			paramsState(params).url = this
		}
		get href() {
			const data = urlState(this)
			const query = urlQuery(data)
			return `${this.origin}${data.pathname}${query === null ? '' : `?${query}`}` +
				(data.fragment === null ? '' : `#${data.fragment}`)
		}
		set href(value) {
			const held = urlState(this); const data = parseAbsoluteUrl(String(value))
			Object.assign(held, data); resetParams(held.params, held.query)
		}
		get protocol() { return urlState(this).protocol }
		set protocol(value) {
			const data = urlState(this)
			value = String(value).toLowerCase().replace(/:$/, '') + ':'
			if (value !== 'http:' && value !== 'https:') throw new TypeError('Unsupported URL scheme')
			data.protocol = value
			if (data.port === String(value === 'https:' ? 443 : 80)) data.port = ''
		}
		get host() { const data = urlState(this); return data.hostname + (data.port ? `:${data.port}` : '') }
		set host(value) {
			const data = urlState(this); const host = parseAuthority(String(value), data.protocol)
			data.hostname = host.hostname; if (host.hasPort) data.port = host.port
		}
		get hostname() { return urlState(this).hostname }
		set hostname(value) {
			const data = urlState(this); const host = parseAuthority(String(value), data.protocol)
			if (host.hasPort) throw new TypeError('Hostname cannot contain a port')
			data.hostname = host.hostname
		}
		get port() { return urlState(this).port }
		set port(value) {
			const data = urlState(this); value = String(value)
			if (!value) { data.port = ''; return }
			const host = parseAuthority(`${data.hostname}:${value}`, data.protocol)
			data.port = host.port
		}
		get pathname() { return urlState(this).pathname }
		set pathname(value) {
			const data = urlState(this)
			value = String(value); if (value.includes('\\')) throw new TypeError('Invalid URL path')
			data.pathname = urlEncode(normalizePath(value[0] === '/' ? value : `/${value}`), 'path')
		}
		get search() { const query = urlQuery(urlState(this)); return query ? `?${query}` : '' }
		set search(value) {
			const data = urlState(this); value = String(value)
			if (!value) data.query = null
			else { if (value[0] === '?') value = value.slice(1); data.query = urlEncode(value, 'query') }
			resetParams(data.params, data.query)
		}
		get hash() { const fragment = urlState(this).fragment; return fragment ? `#${fragment}` : '' }
		set hash(value) {
			const data = urlState(this); value = String(value)
			if (!value) data.fragment = null
			else { if (value[0] === '#') value = value.slice(1); data.fragment = urlEncode(value, 'fragment') }
		}
		get origin() { const data = urlState(this); return `${data.protocol}//${this.host}` }
		set origin(value) { urlState(this); throw new TypeError('origin is read-only') }
		get searchParams() { return urlState(this).params }
		set searchParams(value) { urlState(this); throw new TypeError('searchParams is read-only') }
		toString() { urlState(this); return this.href }
		toJSON() { urlState(this); return this.href }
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
		set(name, value) {
			const pairs = headerState(this)
			name = headerName(name)
			value = headerValue(value)
			let first = -1
			for (let index = 0; index < pairs.length; index++) {
				if (pairs[index][0] !== name) continue
				if (first < 0) {
					first = index
					pairs[index][1] = value
				} else {
					pairs.splice(index--, 1)
				}
			}
			if (first < 0) pairs.push([name, value])
		}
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
	const useBody = data => {
		if (data.used) throw new TypeError('Body is already used')
		data.used = true
	}
	const fetchError = (error, signal) =>
		error?.name === 'AbortError' && signal?.aborted ? signal.reason : error
	const streamBody = (data, { read, abort }, signal) => {
		const detach = () => signal?.removeEventListener('abort', abort)
		data.read = signal ? () => read().then(chunk => {
			if (chunk === null) detach()
			return chunk
		}, error => { detach(); throw fetchError(error, signal) }) : read
		let started = false, ended = false, reading = false
		const start = () => { useBody(data); started = true }
		return {
			[Symbol.asyncIterator]() { return this },
			async next() {
				if (!started) start()
				if (ended) return { done: true }
				// Refuse an overlapping read here: data.read detaches the signal on any rejection.
				if (reading) throw new TypeError('response read already pending')
				reading = true
				try {
					const value = await data.read()
					if (value !== null) return { done: false, value }
					ended = true
					return { done: true }
				} finally { reading = false }
			},
			async return() {
				if (!started) start()
				ended = true
				abort()
				detach()
				return { done: true }
			}
		}
	}
	const drain = async data => {
		const chunks = []
		let length = 0
		for (;;) {
			const chunk = await data.read()
			if (chunk === null) break
			chunks.push(chunk)
			length += chunk.length
		}
		const bytes = new Uint8Array(length)
		let offset = 0
		for (const chunk of chunks) {
			bytes.set(chunk, offset)
			offset += chunk.length
		}
		return bytes
	}
	class Response {
		constructor(secret, data, transport, signal) {
			if (secret !== token) throw new TypeError('Illegal constructor')
			data.used = false
			responses.set(this, data)
			if (transport) Object.defineProperty(this, 'body', { value: streamBody(data, transport, signal) })
		}
		get status() { return responseState(this).status }
		get statusText() { return responseState(this).reason }
		get ok() { const status = this.status; return status >= 200 && status <= 299 }
		get url() { return responseState(this).url }
		get redirected() { return responseState(this).redirected }
		get headers() { return responseState(this).headers }
		get bodyUsed() { return responseState(this).used }
		async arrayBuffer() {
			const data = responseState(this)
			useBody(data)
			const bytes = data.read ? await drain(data) : data.body
			// The body view is single-take and never escapes, so a view that
			// covers its whole buffer can hand the buffer over without a copy.
			if (bytes.byteOffset === 0 && bytes.byteLength === bytes.buffer.byteLength) return bytes.buffer
			return bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength)
		}
		async text() {
			const data = responseState(this)
			useBody(data)
			return natives.decodeUtf8(data.read ? await drain(data) : data.body)
		}
		async json() { return JSON.parse(await this.text()) }
	}

	const fetch = async (url, init = {}) => {
		if (!init || typeof init !== 'object' || Array.isArray(init))
			throw new TypeError('fetch init must be an object')
		let current = new URL(url)
		if (init.method !== undefined && typeof init.method !== 'string')
			throw new TypeError('method must be a string')
		let method = (init.method ?? 'GET').toUpperCase()
		if (method === 'CONNECT' || method === 'TRACE' || method === 'TRACK')
			throw new TypeError('Forbidden request method')
		const headers = new Headers(init.headers === undefined ? [] : init.headers)
		let body = init.body === null ? undefined : init.body
		if (body !== undefined && typeof body !== 'string' && !(body instanceof Uint8Array))
			throw new TypeError('body must be a string or Uint8Array')
		if (body !== undefined && (method === 'GET' || method === 'HEAD'))
			throw new TypeError('GET and HEAD cannot have a body')
		const signal = init.signal == null ? undefined : init.signal
		if (signal !== undefined && !signals.has(signal)) throw new TypeError('signal must be an AbortSignal')
		const stream = init.stream
		if (stream !== undefined && typeof stream !== 'boolean') throw new TypeError('stream must be a boolean')
		const redirect = init.redirect ?? 'follow'
		if (!['follow', 'error', 'manual'].includes(redirect)) throw new TypeError('Invalid redirect mode')
		if (typeof body === 'string' && !headers.has('content-type'))
			headers.set('content-type', 'text/plain;charset=UTF-8')
		if (!headers.has('user-agent')) headers.set('user-agent', 'ajo')
		if (!headers.has('accept')) headers.set('accept', '*/*')
		let hops = 0
		for (;;) {
			if (signal?.aborted) throw signal.reason
			const module = await load()
			if (signal?.aborted) throw signal.reason
			const hostname = current.hostname
			const transport = module.request({ host: hostname[0] === '[' ? hostname.slice(1, -1) : hostname,
				port: Number(current.port || (current.protocol === 'https:' ? 443 : 80)),
				tls: current.protocol === 'https:', method, path: current.pathname + current.search,
				headers: headerState(headers).map(pair => pair.slice()), body, stream,
				maxBody: init.maxBody, connectTimeoutMs: init.connectTimeoutMs, timeoutMs: init.timeoutMs })
			const cancel = transport.abort
			if (signal) signal.addEventListener('abort', cancel, { once: true })
			let raw, location, response
			try {
				raw = await transport.promise
				const responseHeaders = new Headers(raw.headers)
				const isRedirect = [301, 302, 303, 307, 308].includes(raw.status)
				location = isRedirect && responseHeaders.get('location')
				if (!location || redirect === 'manual') {
					response = new Response(token, { ...raw, headers: responseHeaders, url: current.href,
						redirected: hops > 0 }, stream && transport, signal)
					return response
				}
			} catch (error) {
				if (stream) transport.abort()
				throw fetchError(error, signal)
			} finally {
				if (!stream || !response) signal?.removeEventListener('abort', cancel)
			}
			if (stream) transport.abort()
			if (redirect === 'error') throw new TypeError('Redirect is not allowed')
			if (hops === 5) throw new TypeError('Too many redirects')
			const next = new URL(location, current)
			if (((raw.status === 301 || raw.status === 302) && method === 'POST') ||
				(raw.status === 303 && method !== 'GET' && method !== 'HEAD')) {
				method = 'GET'
				body = undefined
				for (const name of ['content-type', 'content-encoding', 'content-language', 'content-location'])
					headers.delete(name)
			}
			if (next.protocol !== current.protocol || next.hostname !== current.hostname || next.port !== current.port) {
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
	globalThis.URL = URL
	globalThis.URLSearchParams = URLSearchParams
	globalThis.TextEncoder = TextEncoder
	globalThis.TextDecoder = TextDecoder
})()
