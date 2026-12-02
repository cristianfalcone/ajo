// The screens plays for the admin, run in the page: the same checks the Playa
// screens runner makes (focus, target size, reflow, reduced motion, forced
// colours), written against the admin's DOM. `install` is serialized into
// every document as an init script, so it must not close over anything.

/** What one play found: the failures, one line per element, empty when it passes. */
export type Finding = { play: string; lines: string[] }

/** The in-page API `install` defines on `window.__plays`. */
export type Plays = {
	/**
	 * Takes the run's credentials and marks with `data-walkthrough-secret`
	 * every element that shows one of them or anything token-shaped, as text
	 * or as a field's value, for the capture to mask. Element names in every
	 * finding are redacted from then on.
	 */
	hide: (values: string[]) => void
	/** Resets the Tab walk and returns how many elements take a Tab stop. */
	rest: () => number
	/** Checks the focused element; null once focus leaves the page or comes back. */
	focus: () => Promise<{ name: string; problem?: string } | null>
	/**
	 * After a modal layer closed: focus is on the control marked
	 * `data-walkthrough-trigger`, with the one focus ring after a key and
	 * none after a pointer. Null when it is, the problem otherwise.
	 */
	returned: (keyboard: boolean) => Promise<string | null>
	target: () => string[]
	reflow: () => string[]
	forced: () => string[]
	motion: (ms: number) => Promise<string[]>
}

export function install() {
	type Rgba = [number, number, number, number]
	const interactive = 'a[href], button, input:not([type="hidden"]), select, textarea, summary, [tabindex]:not([tabindex="-1"]), [role="button"], [role="checkbox"], [role="link"], [role="radio"], [role="switch"], [role="tab"]'

	// A one-time credential is 32 random bytes in base64url, with an `ajoinv_`
	// prefix on invitations: any run of 43 such characters is taken for one.
	const shape = /[\w-]{43,}/g
	let hidden: string[] = []
	// Before any truncation, so no part of a credential is left to print.
	const redact = (text: string) => hidden.reduce((result, value) => result.split(value).join('[redacted]'), text).replace(shape, '[redacted]')
	const secret = (text: string) => hidden.some(value => text.includes(value)) || text.search(shape) >= 0

	const describe = (element: Element) => {
		const slot = element.getAttribute('data-slot')
		const name = redact(element.getAttribute('aria-label') ?? element.textContent?.trim().replace(/\s+/g, ' ') ?? '').slice(0, 40)
		return `${element.localName}${slot ? `[data-slot=${slot}]` : ''}${name ? ` "${name}"` : ''}`
	}

	const shown = () => [...document.querySelectorAll<HTMLElement>(interactive)].filter(element => {
		const style = getComputedStyle(element)
		const rect = element.getBoundingClientRect()
		return rect.width > 1 && rect.height > 1 && style.visibility !== 'hidden' && Number(style.opacity) > 0
	})

	let paint: CanvasRenderingContext2D | undefined
	// Any computed colour (oklch included) as sRGB through a canvas.
	const rgba = (color: string): Rgba => {
		paint ??= document.createElement('canvas').getContext('2d', { willReadFrequently: true })!
		paint.fillStyle = '#010203'
		paint.fillStyle = color
		paint.clearRect(0, 0, 1, 1)
		paint.fillRect(0, 0, 1, 1)
		const [r, g, b, a] = paint.getImageData(0, 0, 1, 1).data
		return [r, g, b, a / 255]
	}
	const over = ([r, g, b, a]: Rgba, [br, bg, bb]: Rgba): Rgba => [r * a + br * (1 - a), g * a + bg * (1 - a), b * a + bb * (1 - a), 1]
	const luminance = ([r, g, b]: Rgba) => {
		const linear = (value: number) => {
			const channel = value / 255
			return channel <= 0.04045 ? channel / 12.92 : ((channel + 0.055) / 1.055) ** 2.4
		}
		return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
	}
	const contrast = (a: Rgba, b: Rgba) => {
		const [light, dark] = [luminance(a), luminance(b)].sort((x, y) => y - x)
		return (light + 0.05) / (dark + 0.05)
	}
	const surface = (element: Element | null): Rgba => {
		const layers: Rgba[] = []
		for (let node = element; node; node = node.parentElement) {
			const color = rgba(getComputedStyle(node).backgroundColor)
			if (color[3] > 0) layers.push(color)
			if (color[3] >= 1) break
		}
		return layers.reduceRight<Rgba>((below, layer) => over(layer, below), [255, 255, 255, 1])
	}
	const split = (value: string, separator: RegExp) => {
		const parts: string[] = []
		let depth = 0
		let start = 0
		for (let index = 0; index < value.length; index++) {
			const char = value[index]
			if (char === '(') depth++
			else if (char === ')') depth--
			else if (!depth && separator.test(char)) {
				parts.push(value.slice(start, index))
				start = index + 1
			}
		}
		parts.push(value.slice(start))
		return parts.map(part => part.trim()).filter(Boolean)
	}
	const shadows = (value: string) => value === 'none' ? [] : split(value, /,/).map(layer => {
		const words = split(layer, /\s/)
		return { color: words.find(word => word !== 'inset' && !/^[-+.\d]/.test(word)), inset: words.includes('inset'), layer }
	})
	type Indicator = { boxShadow: string; outline: string }
	const indicator = (element: Element): Indicator => {
		const style = getComputedStyle(element)
		return {
			boxShadow: style.boxShadow,
			outline: style.outlineStyle === 'none' || Number.parseFloat(style.outlineWidth) === 0
				? 'none'
				: `${style.outlineStyle} ${style.outlineWidth} ${style.outlineColor}`,
		}
	}

	let resting = new WeakMap<Element, Indicator>()
	let visited = new WeakSet<Element>()

	const plays = {
		hide(values) {
			hidden = values
			for (const marked of document.querySelectorAll('[data-walkthrough-secret]')) marked.removeAttribute('data-walkthrough-secret')
			const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT)
			for (let node = walker.nextNode(); node; node = walker.nextNode()) {
				if (secret(node.textContent ?? '')) node.parentElement?.setAttribute('data-walkthrough-secret', '')
			}
			for (const field of document.querySelectorAll<HTMLInputElement | HTMLTextAreaElement>('input, textarea')) {
				if (secret(field.value)) field.setAttribute('data-walkthrough-secret', '')
			}
		},

		// Blurs rather than focusing the root: a modal dialog makes everything
		// outside it inert, so focus there would stay on the field it opened on
		// and that field's ring would pass for its resting state.
		rest() {
			;(document.activeElement as HTMLElement | null)?.blur()
			if (document.activeElement && document.activeElement !== document.body) throw new Error(`Focus stayed on ${describe(document.activeElement)} after blur`)
			resting = new WeakMap()
			visited = new WeakSet()
			for (const element of document.body.querySelectorAll('*')) resting.set(element, indicator(element))
			return shown().filter(element => element.tabIndex >= 0 && !element.matches(':disabled')).length
		},

		// One focus ring: never the native outline, and an outline or shadow on
		// the element or an ancestor that differs from rest, at 3:1 against its
		// surface, measured once the ring's transition has finished.
		async focus() {
			const element = document.activeElement
			if (!element || element === document.body || !document.body.contains(element) || visited.has(element)) return null
			visited.add(element)
			await Promise.race([
				Promise.all(document.getAnimations().filter(animation => animation instanceof CSSTransition).map(animation => animation.finished.catch(() => undefined))),
				new Promise(resolve => setTimeout(resolve, 1000)),
			])
			const name = describe(element)
			if (!element.matches(':focus-visible')) return { name, problem: 'took keyboard focus without :focus-visible' }
			if (getComputedStyle(element).outlineStyle === 'auto') return { name, problem: 'shows the native focus outline' }
			let best = 0
			for (let node: Element | null = element; node && node !== document.body; node = node.parentElement) {
				const rest = resting.get(node) ?? { boxShadow: 'none', outline: 'none' }
				const now = indicator(node)
				const colors: Array<[string, boolean]> = []
				if (now.outline !== rest.outline && now.outline !== 'none') colors.push([getComputedStyle(node).outlineColor, false])
				const before = new Set(shadows(rest.boxShadow).map(({ layer }) => layer))
				for (const { color, inset, layer } of shadows(now.boxShadow)) if (!before.has(layer) && color) colors.push([color, inset])
				for (const [color, inset] of colors) {
					const behind = surface(inset ? node : node.parentElement)
					best = Math.max(best, contrast(over(rgba(color), behind), behind))
				}
			}
			if (best === 0) return { name, problem: 'shows no focus indicator' }
			if (best < 3) return { name, problem: `focus indicator is ${best.toFixed(2)}:1 against its surface, under 3:1` }
			return { name }
		},

		// The ring is measured against the trigger's resting state from the
		// last `rest`, taken while the layer was open and held focus.
		async returned(keyboard: boolean): Promise<string | null> {
			const element = document.activeElement
			if (!element?.hasAttribute('data-walkthrough-trigger')) {
				return `focus went to ${element && element !== document.body ? describe(element) : 'the page'}, not back to the control that opened the layer`
			}
			if (!keyboard) return element.matches(':focus-visible') ? `${describe(element)} shows the focus ring after a pointer close` : null
			visited.delete(element)
			const found = await plays.focus()
			return found?.problem ? `${found.name} ${found.problem} after Escape` : null
		},

		// WCAG 2.2 SC 2.5.8: 24 by 24 CSS px, or a 24 px circle that touches no
		// other target. Links inside a line of text are exempt.
		target() {
			const elements = shown().filter(element => !(element.localName === 'a' && getComputedStyle(element).display === 'inline'))
			const targets = elements.map(element => ({ element, rect: element.getBoundingClientRect() }))
			const small = (rect: DOMRect) => rect.width < 24 || rect.height < 24
			const centre = (rect: DOMRect) => [rect.left + rect.width / 2, rect.top + rect.height / 2]
			const gap = (x: number, y: number, rect: DOMRect) =>
				Math.hypot(Math.max(rect.left - x, 0, x - rect.right), Math.max(rect.top - y, 0, y - rect.bottom))
			return targets.filter(({ element, rect }) => {
				if (!small(rect)) return false
				const [x, y] = centre(rect)
				return targets.some(other => {
					if (other.element === element || other.element.contains(element) || element.contains(other.element)) return false
					if (small(other.rect)) {
						const [ox, oy] = centre(other.rect)
						return Math.hypot(ox - x, oy - y) < 24 || gap(x, y, other.rect) < 12
					}
					return gap(x, y, other.rect) < 12
				})
			}).map(({ element, rect }) => `${describe(element)} is ${Math.round(rect.width)}x${Math.round(rect.height)}, under 24 px without spacing`)
		},

		// SC 1.4.10 at the current width: the page itself does not scroll sideways.
		reflow() {
			const root = document.scrollingElement ?? document.documentElement
			return root.scrollWidth > root.clientWidth + 1 ? [`the page scrolls horizontally at ${innerWidth} px: ${root.scrollWidth} > ${root.clientWidth}`] : []
		},

		// Under forced colours shadows are dropped: text fields, selects and the
		// primary button keep a border or an outline the system colours paint.
		forced() {
			if (!matchMedia('(forced-colors: active)').matches) return ['forced colours are not active']
			const bounded = 'input:not([type="checkbox"], [type="radio"], [type="range"], [type="hidden"]), textarea, select, [data-slot="button"][data-variant="default"]'
			return shown().filter(element => element.matches(bounded)).filter(element => {
				const style = getComputedStyle(element)
				if (style.forcedColorAdjust === 'none') return true
				const border = (['Top', 'Right', 'Bottom', 'Left'] as const)
					.every(side => style[`border${side}Style`] !== 'none' && Number.parseFloat(style[`border${side}Width`]) > 0)
				return !(border || (style.outlineStyle !== 'none' && Number.parseFloat(style.outlineWidth) > 0))
			}).map(element => `${describe(element)} has no boundary without shadows`)
		},

		// Under reduced motion no running animation or transition moves anything.
		async motion(ms: number) {
			const seen = new Set<string>()
			const deadline = performance.now() + ms
			while (performance.now() < deadline) {
				for (const animation of document.getAnimations()) {
					const effect = animation.effect as KeyframeEffect | null
					const properties = animation instanceof CSSTransition
						? [animation.transitionProperty]
						: (effect?.getKeyframes() ?? []).flatMap(frame => Object.keys(frame))
					const moved = properties.filter(property => /^(?:transform|translate|scale|rotate)$/.test(property))
					if (moved.length && effect?.target) seen.add(`${describe(effect.target)} ${moved.join(' ')}`)
				}
				await new Promise(resolve => requestAnimationFrame(resolve))
			}
			return [...seen].map(motion => `${motion} moves under reduced motion`)
		},
	} satisfies Plays

	;(window as unknown as { __plays: Plays }).__plays = plays
}
