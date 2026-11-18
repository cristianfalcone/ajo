import { isVNode } from './jsx.js'

export const symbol = name => Symbol.for('ajo.' + name)

export const Generator = symbol('generator')
export const Args = symbol('args')

export function* iterate() { while (true) yield this[Args] }

const control = key => key == 'key' || key == 'skip' || key == 'memo'

export const reserved = key => key == 'nodeName' || key == 'children' || control(key)

export const walk = (h, fn) => {

	if (h == null || typeof h == 'boolean') return

	if (isVNode(h)) {

		if (typeof h.nodeName != 'function') return fn(h)

		const { nodeName, ...rest } = h

		if (nodeName.prototype?.next) fn(split(nodeName, rest))

		else walk(nodeName(rest), fn)

	} else if (typeof h == 'object' && Symbol.iterator in h) for (h of h) walk(h, fn)

	else fn(String(h))
}

const split = (fn, h) => {

	const attrs = { ...fn.attrs }, args = {}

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
