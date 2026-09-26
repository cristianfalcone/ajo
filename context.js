export const Context = Symbol.for('ajo.context')

export const context = fallback => {

	const key = Symbol()

	return (...args) => !component
		? fallback
		: args.length
			? component[Context][key] = args[0]
			: key in component[Context]
				? component[Context][key]
				: fallback
}

let component = null

export const current = (...args) => args.length ? (component = args[0]) : component
