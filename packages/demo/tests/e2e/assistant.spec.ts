import { once } from 'node:events'
import { createServer, type RequestListener, type Server, type ServerResponse } from 'node:http'
import { expect, test } from './test'
import { goto, ready, signin } from './helpers'

// Stands in for the agent at the address tests/e2e-server.ts configures.
async function listen(handler: RequestListener) {
	const agent = createServer(handler)
	agent.listen(5181, '127.0.0.1')
	await once(agent, 'listening')
	return agent
}

async function close(agent: Server) {
	const closed = once(agent, 'close')
	agent.close()
	agent.closeAllConnections()
	await closed
}

const delta = (text: string) => JSON.stringify({ text }) + '\n'

test('a card arrives before its table and the whole reply survives a reload', async ({ page }, testInfo) => {
	test.skip(testInfo.project.name === 'ajo', 'The engine cannot reach an agent on its own host')
	const opened = Promise.withResolvers<{ authorization?: string; body: string; res: ServerResponse }>()
	const agent = await listen(async (req, res) => {
		let body = ''
		for await (const chunk of req.setEncoding('utf8')) body += chunk
		res.writeHead(200, { 'Content-Type': 'application/x-ndjson' }).flushHeaders()
		opened.resolve({ authorization: req.headers.authorization, body, res })
	})

	try {
		const items = page.locator('[data-slot="message-scroller-item"]')
		const field = page.getByLabel('Message', { exact: true })
		const question = `Hello ${testInfo.testId} ${testInfo.retry}`

		await signin(page)
		await goto(page, '/assistant')
		await field.fill(question)
		await page.getByRole('button', { name: 'Send' }).click()

		const { authorization, body, res } = await opened.promise
		expect(authorization).toBe('Bearer ajo-e2e-only-assistant-token')
		expect(JSON.parse(body).messages.at(-1)).toEqual({ role: 'user', text: question })
		await expect(items.last()).toContainText('Waiting for a reply...')
		await expect(field).toBeDisabled()

		res.write('{"text":"First"}\n')
		await expect(items.last()).toContainText('First')
		await expect(field).toBeDisabled()

		const card = items.last().locator('[data-slot="card"]')
		const table = card.getByRole('table')
		res.write(delta(' second\n```ui\n{"id":"root","type":"Card","title":"Plans","children":["t"]}\n'))
		await expect(items.last()).toContainText('First second')
		await expect(card.getByText('Plans', { exact: true })).toBeVisible()
		await expect(items.last().getByRole('table')).toHaveCount(0)
		await expect(field).toBeDisabled()

		res.end(delta('{"id":"t","type":"Table","columns":["Plan","Price"],"rows":[["Base","$10"]]}\n```\nAll prices are monthly.') + '{"done":true}\n')
		const complete = async () => {
			await expect(items.last().getByText('First second', { exact: true })).toBeVisible()
			await expect(card.getByText('Plans', { exact: true })).toBeVisible()
			await expect(table.getByRole('columnheader')).toHaveText(['Plan', 'Price'])
			await expect(table.getByRole('cell')).toHaveText(['Base', '$10'])
			await expect(items.last().getByText('All prices are monthly.', { exact: true })).toBeVisible()
		}
		await complete()
		await expect(field).toBeEnabled()
		await expect(field).toHaveValue('')

		await page.setViewportSize({ width: 390, height: 844 })
		await page.reload()
		await ready(page)
		await complete()
		const bounds = await table.boundingBox()
		expect(bounds).not.toBeNull()
		expect(bounds!.x).toBeGreaterThanOrEqual(0)
		expect(bounds!.x + bounds!.width).toBeLessThanOrEqual(390)
		await expect(items.nth(-2)).toContainText(question)
	} finally {
		await close(agent)
	}
})

test('a malformed piece leaves the valid card, a notice and the following prose', async ({ page }, testInfo) => {
	test.skip(testInfo.project.name === 'ajo', 'The engine cannot reach an agent on its own host')
	const agent = await listen((_req, res) => {
		res.writeHead(200, { 'Content-Type': 'application/x-ndjson' })
		res.end(delta('```ui\n{"id":"ok","type":"Card","title":"Saved"}\ninvalid line\n```\nStill here.') + '{"done":true}\n')
	})
	try {
		await signin(page)
		await goto(page, '/assistant')
		await page.getByLabel('Message', { exact: true }).fill('Show a card')
		await page.getByRole('button', { name: 'Send' }).click()
		const reply = page.locator('[data-slot="message-scroller-item"]').last()
		await expect(reply.locator('[data-slot="card-title"]')).toHaveText('Saved')
		await expect(reply.getByRole('status')).toHaveText('Part of this reply could not be shown.')
		await expect(reply.getByText('Still here.', { exact: true })).toBeVisible()
		await expect(reply).not.toContainText('invalid line')
	} finally {
		await close(agent)
	}
})

test('a completed reply form sends its visible choices as the next user message', async ({ page }, testInfo) => {
	test.skip(testInfo.project.name === 'ajo', 'The engine cannot reach an agent on its own host')
	const form = [
		'```ui',
		'{"id":"root","type":"Card","children":["name","plan","news","cancel","book"]}',
		'{"id":"name","type":"Input","name":"name","label":"Name"}',
		'{"id":"plan","type":"Select","name":"plan","label":"Plan","options":["Base","Pro"]}',
		'{"id":"news","type":"Checkbox","name":"news","label":"Newsletter"}',
		'{"id":"book","type":"Button","label":"Book"}',
		'{"id":"cancel","type":"Button","label":"Cancel","variant":"outline"}',
		'```',
	].join('\n')
	const lastMessages: unknown[] = []
	const agent = await listen(async (req, res) => {
		let body = ''
		for await (const chunk of req.setEncoding('utf8')) body += chunk
		lastMessages.push(JSON.parse(body).messages.at(-1))
		res.writeHead(200, { 'Content-Type': 'application/x-ndjson' })
		res.end(delta(lastMessages.length === 1 ? form : 'Booked.') + '{"done":true}\n')
	})
	try {
		await signin(page)
		await goto(page, '/assistant')
		const composer = page.getByRole('textbox', { name: 'Message', exact: true })
		await composer.fill('Help me book a plan')
		await page.getByRole('button', { name: 'Send', exact: true }).click()
		const items = page.locator('[data-slot="message-scroller-item"]')
		const booking = items.filter({ has: page.getByRole('button', { name: 'Book', exact: true }) }).last()
		const name = booking.getByRole('textbox', { name: 'Name', exact: true })
		const plan = booking.getByRole('combobox', { name: 'Plan' })
		const news = booking.getByRole('checkbox', { name: 'Newsletter' })
		const book = booking.getByRole('button', { name: 'Book', exact: true })
		await name.fill('Ana')
		await name.press('Enter')
		await expect(name).toBeFocused()
		await expect(book).toBeEnabled()
		await plan.click()
		await page.getByRole('option', { name: 'Pro', exact: true }).click()
		await news.check()
		await book.press('Enter')

		const text = 'Book\nName: Ana\nPlan: Pro\nNewsletter: yes'
		await expect.poll(() => lastMessages[1]).toEqual({ role: 'user', text })
		await expect(items.last()).toContainText('Booked.')
		await expect(items.nth(-2).locator('[data-slot="bubble-content"]')).toHaveJSProperty('textContent', text)
		expect(lastMessages).toHaveLength(2)
		await expect(composer).toBeEnabled()
		for (const control of [name, plan, news, book, booking.getByRole('button', { name: 'Cancel' })])
			await expect(control).toBeDisabled()
	} finally {
		await close(agent)
	}
})
