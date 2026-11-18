import { isVNode } from './jsx.js'

export const symbol = name => Symbol.for('ajo.' + name)

export const Generator = symbol('generator')
export const Args = symbol('args')

export function* iterate() { while (true) yield this[Args] }

const control = key => key == 'nodeName' || key == 'key' || key == 'skip' || key == 'memo'

export const reserved = key => key == 'children' || control(key)

export const walk = (h, fn) => {

	if (h == null || typeof h == 'boolean') return

	if (isVNode(h)) {

		const type = h.nodeName

		if (typeof type != 'function') return fn(h)

		if (type.prototype?.next) return fn(split(h))

		const { nodeName, ...args } = h

		walk(type(args), fn)

	} else if (typeof h == 'object' && Symbol.iterator in h) for (h of h) walk(h, fn)

	else fn(String(h))
}

const split = h => {

	const fn = h.nodeName, attrs = { ...fn.attrs }, args = {}

	for (const key of Object.keys(h)) {

		if (key.startsWith('attr:')) attrs[key.slice(5)] = h[key]

		else if (control(key) || key == 'ref' || key.startsWith('set:')) attrs[key] = h[key]

		else args[key] = h[key]
	}

	attrs.nodeName = fn.is ?? 'div'

	attrs[Generator] = fn

	attrs[Args] = args

	return attrs
}
