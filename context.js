import { Context, current } from './walk.js'

export { current }

export const context = fallback => {

	const key = Symbol()

	return (...args) => {

		const host = current()

		return !host
			? fallback
			: args.length
				? host[Context][key] = args[0]
				: key in host[Context]
					? host[Context][key]
					: fallback
	}
}
