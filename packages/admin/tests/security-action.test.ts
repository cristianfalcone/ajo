// @vitest-environment happy-dom
import { render } from 'ajo'
import { jsx } from 'ajo/jsx-runtime'
import { afterEach, beforeEach, expect, test, vi } from 'vitest'
import Page from '../src/(app)/page'
import type { Data } from '../src/host'

const data: Data = {
	host: { kind: 'missing' }, apps: { kind: 'missing' },
	self: { name: 'admin', uptime: 1, rss: 1 }, operable: true,
	alerts: { ran: 1, channel: 'unconfigured', incidents: [
		{ key: 'security', title: 'Security fixes available', detail: 'openssh', since: 1 },
	] },
}
const response = (value: unknown, status = 200) => new Response(JSON.stringify(value), {
	status, headers: { 'Content-Type': 'application/json' },
})
const draw = (ops?: Data['ops'], alerts = data.alerts) => render(jsx(Page, {
	params: {}, loading: false, data: { ...data, ops, alerts },
}), document.body)
const button = () => {
	const found = Array.from(document.querySelectorAll('button')).find(item => /security fixes|Applying/.test(item.textContent ?? ''))
	if (!found) throw new Error('security update button missing')
	return found
}
const result = (state: 'succeeded' | 'failed' | 'refused', detail: string, id = 'security-test'): Data['ops'] => [
	{ id, kind: 'ops', target: 'host', state, detail, generated: 1, operation: 'update' },
]

beforeEach(() => {
	vi.stubGlobal('fetch', vi.fn(async () => response({ id: 'security-test' })))
	draw()
})
afterEach(() => {
	render(null, document.body)
	vi.useRealTimers()
	vi.unstubAllGlobals()
})

test('keeps the accepted update pending until its own host result, then shows failure', async () => {
	button().click()
	await vi.waitFor(() => expect(fetch).toHaveBeenCalledOnce())
	await new Promise(resolve => setTimeout(resolve, 0))
	expect(vi.mocked(fetch).mock.calls[0][0]).toBe('?/operate')
	expect(JSON.parse(String(vi.mocked(fetch).mock.calls[0][1]?.body))).toEqual({ verb: 'update', app: 'host' })
	expect(button().disabled).toBe(true)
	draw(result('succeeded', 'applied_1', 'another-request'))
	expect(button().disabled).toBe(true)
	button().click()
	expect(fetch).toHaveBeenCalledOnce()
	draw(result('failed', 'failed_openssh'))
	expect(document.body.textContent).toContain('failed_openssh')
	expect(button().disabled).toBe(false)
})

test.each([
	['succeeded', 'applied_2', 'Security fixes applied'],
	['succeeded', 'applied_2_reboot_recommended', 'Restart the host'],
	['succeeded', 'no_findings', 'No security fixes are currently needed'],
	['refused', 'host_only', 'host_only'],
	['failed', 'failed_recheck_reboot_recommended', 'Restart the host'],
] as const)('shows %s/%s even when the security incident disappears', async (state, detail, message) => {
	button().click()
	await vi.waitFor(() => expect(fetch).toHaveBeenCalledOnce())
	await new Promise(resolve => setTimeout(resolve, 0))
	draw(result(state, detail), { ran: 2, channel: 'unconfigured', incidents: [] })
	expect(document.body.textContent).toContain(message)
})

test('shows request errors and lets the operator retry', async () => {
	vi.mocked(fetch).mockResolvedValueOnce(response({ error: { message: 'The host agent is not listening' } }, 503))
	button().click()
	await vi.waitFor(() => expect(document.body.textContent).toContain('The host agent is not listening'))
	expect(button().disabled).toBe(false)
	button().click()
	await vi.waitFor(() => expect(fetch).toHaveBeenCalledTimes(2))
	expect(document.body.textContent).not.toContain('The host agent is not listening')
})

test('reports an unconfirmed timeout and still accepts a late correlated result', async () => {
	vi.useFakeTimers()
	button().click()
	await vi.advanceTimersByTimeAsync(310_000)
	expect(document.body.textContent).toContain('No result received from the host')
	draw(result('failed', 'failed_packages'))
	expect(document.body.textContent).toContain('failed_packages')
	expect(document.body.textContent).not.toContain('No result received from the host')
})

test('releases the pending timer on unmount', async () => {
	vi.useFakeTimers()
	button().click()
	await vi.advanceTimersByTimeAsync(0)
	render(null, document.body)
	await vi.advanceTimersByTimeAsync(0)
	expect(vi.getTimerCount()).toBe(0)
})
