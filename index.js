import { Context, current, setCurrent } from './context.js'
import { Args, Generator, iterate, reserved, symbol, walk } from './walk.js'

const { isArray } = Array, { assign, hasOwn, keys } = Object

const Key = symbol('key')
const Keyed = symbol('keyed')
const Memo = symbol('memo')
const Cache = symbol('cache')
const Iterator = symbol('iterator')
const Render = symbol('render')
const Controller = symbol('controller')

export const render = (h, el, child = el.firstChild, ref = null) => {

	walk(h, h => {

		const node = typeof h == 'string' ? text(h, child, ref) : element(h, el, child, ref)

		if (node != child) {

			if (child == null || node != child.nextSibling) return before(el, node, child ?? ref)

			if (child.contains(document.activeElement)) el.insertBefore(node, child)

			else el.insertBefore(child, ref)
		}

		child = node.nextSibling
	})

	if (child && !ref && child == el.firstChild) {

		const gone = [...el.children]

		el[Keyed]?.clear()

		el.textContent = ''

		for (const node of gone) unref(node)

	} else while (child && child != ref) {

		const node = child.nextSibling

		el.removeChild(child)

		unref(child, el)

		child = node
	}
}

const text = (h, node, ref) => {

	while (node && node != ref && node.nodeType != 3) node = node.nextSibling

	if (node == null || node == ref) return document.createTextNode(h)

	if (node.data != h) node.data = h

	return node
}

const element = (h, el, node, ref) => {

	const nodeName = h.nodeName, key = h.key, gen = h[Generator]

	if (node && key != null && ref == null) node = el[Keyed]?.get(key) ?? node

	while (node && node != ref) {

		const k = node[Key], g = node[Generator]

		if (node.localName == nodeName && (k == null || k == key) && (!g || g == gen)) break

		node = k != null ? null : node.nextElementSibling
	}

	if (node == null || node == ref) node = document.createElementNS(h.xmlns ?? el.namespaceURI, nodeName)

	if (key != null) (el[Keyed] ??= new Map()).set(node[Key] = key, node)

	if (!node[Cache] || h.memo == null || some(node[Memo], h.memo)) {

		attrs(node[Cache], h, node)

		if (!h.skip) {

			if (gen) run(gen, h[Args], node)

			else if (!node[Cache] && (typeof h.children == 'string' || typeof h.children == 'number')) node.textContent = h.children + ''

			else render(h.children, node)
		}

		node[Memo] = h.memo

		node[Cache] = h
	}

	return node
}

const attrs = (cache, h, node) => {

	for (const key of cache ? keys(cache) : node.getAttributeNames())
		if (!hasOwn(h, key)) attr(node, key)

	for (const key of keys(h)) {

		const value = h[key]

		if (!cache || cache[key] !== value) attr(node, key, value)
	}
}

const attr = (node, key, value) => {

	if (reserved(key)) return

	if (key == 'ref' && typeof value == 'function') value(node)

	else if (key.startsWith('set:')) node[key.slice(4)] = value

	else if (value == null || value === false) node.removeAttribute(key)

	else {

		if (value === true) value = ''

		if (key == 'class' && typeof node.className == 'string') node.className = value

		else node.setAttribute(key, value)
	}
}

const some = (a, b) =>

	isArray(a) && isArray(b) ? a.length != b.length || a.some((v, i) => v !== b[i]) : a !== b

const resetChildren = node => {

	for (let child = node.firstElementChild; child; child = child.nextElementSibling)
		if (typeof child.return != 'function' || child.return()) resetChildren(child)
}

const before = (el, node, child) => {

	if (node.isConnected && node.contains(document.activeElement)) {

		const ref = node.nextSibling

		while (child && child != node) {

			const next = child.nextSibling

			el.insertBefore(child, ref)

			child = next
		}

	} else el.insertBefore(node, child)
}

const unref = (root, parent) => {

	if (root[Memo] == unref) return

	root[Memo] = unref

	const clean = node => {

		for (let child = node.firstElementChild, next; child; child = next) {

			next = child.nextElementSibling

			clean(child)
		}

		const map = (node.parentNode ?? parent)?.[Keyed]

		if (map?.get(node[Key]) == node) map.delete(node[Key])

		if (typeof node.return == 'function') node.return(false)

		if (typeof node[Cache]?.ref == 'function') node[Cache].ref(null)
	}

	clean(root)
}

let observer

const run = (fn, args, el) => {

	if (!el[Generator]) {

		if (!observer) (observer = new MutationObserver(records => {

			for (const record of records) for (const node of record.removedNodes) if (node.nodeType == 1 && !node.isConnected) unref(node, record.target)

		})).observe(document, { childList: true, subtree: true })

		assign(el, methods)[Context] = Object.create(current()?.[Context] ?? null)

		el[Generator] = fn
	}

	const prev = el[Args] ??= args

	for (const key of keys(prev)) if (!hasOwn(args, key)) delete prev[key]

	assign(prev, args)

	el[Render]()
}

const methods = {

	[Symbol.iterator]: iterate,

	[Render]() {

		const parent = current()

		setCurrent(this)

		try {

			if (!this[Iterator]) {

				this.signal = (this[Controller] = new AbortController()).signal

				this[Iterator] = this[Generator].call(this, this[Args])
			}

			const { value, done } = this[Iterator].next()

			render(value, this)

			if (done) this.return()

		} catch (e) {

			this.throw(e)

		} finally {

			setCurrent(parent)
		}
	},

	next(fn, result) {

		if (this[Iterator] === false || !this.isConnected) return result

		try {

			if (typeof fn == 'function') result = fn.call(this, this[Args])

		} catch (e) {

			return this.throw(e)
		}

		if (!current()?.contains(this)) this[Render]()

		return result
	},

	throw(value) {

		for (let el = this; el; el = el.parentNode) if (el[Iterator]?.throw) try {

			return render(el[Iterator].throw(value).value, el)

		} catch (e) {

			value = e
		}

		throw value
	},

	return(deep = true) {

		const iterator = this[Iterator]

		if (iterator === false) return

		this[Iterator] = false

		if (deep) resetChildren(this)

		try {

			iterator?.return()

		} catch (e) {

			this.throw(e)

		} finally {

			this[Controller]?.abort()

			this[Iterator] = null
		}
	}
}
