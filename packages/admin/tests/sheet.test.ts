// @vitest-environment happy-dom
import { afterEach, expect, test, vi } from 'vitest'
import { layer } from '../src/(app)/apps/[name]/settings/sheet'

afterEach(() => {
	document.body.replaceChildren()
})

// The settings layers open from buttons that are not their dialog's trigger,
// so the layer returns focus itself: with the ring after a keyboard close,
// without it after a pointer, and the browser's choice when nothing says.
test('a layer hands focus back to the control that opened it, with the ring only after a key', async () => {
	const opener = document.createElement('button')
	document.body.append(opener)
	const focus = vi.spyOn(opener, 'focus')
	const view = layer()
	const close = async (event?: Event) => {
		opener.focus()
		view.show()
		view.hide(event)
		await new Promise(requestAnimationFrame)
		return focus.mock.lastCall
	}

	expect(await close(new Event('cancel'))).toEqual([{ focusVisible: true }])
	expect(await close(new KeyboardEvent('keydown', { key: 'Enter' }))).toEqual([{ focusVisible: true }])
	expect(await close(new MouseEvent('click', { detail: 0 }))).toEqual([{ focusVisible: true }])
	expect(await close(new MouseEvent('click', { detail: 1 }))).toEqual([{ focusVisible: false }])
	expect(await close()).toEqual([{ focusVisible: undefined }])
})
