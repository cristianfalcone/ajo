export const Context = Symbol.for('ajo.context')

let host = null

export const current = () => host

export const setCurrent = value => { host = value }

export const context = fallback => {

	const key = Symbol()

	return (...args) => !host
		? fallback
		: args.length
			? host[Context][key] = args[0]
			: key in host[Context]
				? host[Context][key]
				: fallback
}
