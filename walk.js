import { isVNode } from './jsx.js'

const { keys } = Object

export const Context = Symbol.for('ajo.context')
export const Generator = Symbol.for('ajo.generator')
export const Args = Symbol.for('ajo.args')

export const defaults = { tag: 'div' }

let host = null

export const current = () => host

export const setCurrent = value => { host = value }

export function* iterate() { while (true) yield this[Args] }

export const reserved = key => key == 'nodeName' || key == 'children' || key == 'key' || key == 'skip' || key == 'memo'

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

	for (const key of keys(h)) {

		if (key.startsWith('attr:')) attrs[key.slice(5)] = h[key]

		else if (key == 'key' || key == 'skip' || key == 'memo' || key == 'ref' || key.startsWith('set:')) attrs[key] = h[key]

		else args[key] = h[key]
	}

	attrs.nodeName = fn.is ?? defaults.tag

	attrs[Generator] = fn

	attrs[Args] = args

	return attrs
}
