import { Context, current, setCurrent } from './context.js'
import { Args, Generator, iterate, reserved, walk } from './walk.js'

const { keys } = Object

const Void = new Set(['area', 'base', 'br', 'col', 'embed', 'hr', 'img', 'input', 'keygen', 'link', 'meta', 'param', 'source', 'track', 'wbr'])

const escape = s => s.replace(/[&<>"']/g, c => `&#${c.charCodeAt(0)};`)

const Tag = /^[A-Za-z][\w:.-]*$/, Attr = /^[^\s"'/>=\0-\x1F\x7F]+$/

const noop = () => { }

export const render = h => {

	if (typeof h == 'string' || typeof h == 'number') return escape(String(h))

	let html = ''

	walk(h, h => html += typeof h == 'string' ? escape(h) : h[Generator] ? run(h) : element(h))

	return html
}

const element = h => {

	const nodeName = typeof h.nodeName == 'string' && Tag.test(h.nodeName) ? h.nodeName : 'div'

	let a = ''

	for (const key of keys(h)) {

		const value = h[key]

		if (reserved(key) || key == 'ref' || key.startsWith('set:') || !Attr.test(key) || value == null || value === false) continue

		a += value === true ? ` ${key}` : ` ${key}="${escape(String(value))}"`
	}

	return Void.has(nodeName) ? `<${nodeName}${a}>` : `<${nodeName}${a}>${render(h.children)}</${nodeName}>`
}

const run = h => {

	const fn = h[Generator], args = h[Args], parent = current(), controller = new AbortController()

	const instance = {

		[Symbol.iterator]: iterate,

		[Context]: Object.create(parent?.[Context] ?? null),

		[Args]: args,

		signal: controller.signal,

		next: noop,

		return: noop,

		throw: value => { throw value }
	}

	const iterator = fn.call(instance, args)

	setCurrent(instance)

	try {

		h.children = iterator.next().value

		return element(h)

	} catch (error) {

		h.children = iterator.throw(error).value

		return element(h)

	} finally {

		iterator.return()

		controller.abort()

		setCurrent(parent)
	}
}
