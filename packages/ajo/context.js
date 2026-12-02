export const Context = Symbol.for('ajo.context')

let host = null

export const current = (value = host) => host = value

export const context = fallback => {

	const key = Symbol()

	return (...args) => {

		if (host && args.length) return host[Context][key] = args[0]

		return host && key in host[Context] ? host[Context][key] : fallback
	}
}
