import { once } from 'node:events'
import { createServer, type ServerResponse } from 'node:http'
import { expect, test } from './test'
import { goto, ready, signin } from './helpers'

test('an assistant reply grows while it arrives and stays when it ends', async ({ page }, testInfo) => {
	test.skip(testInfo.project.name === 'ajo', 'The engine cannot reach an agent on its own host')

	// Stands in for the agent at the address tests/e2e-server.ts configures.
	const opened = Promise.withResolvers<{ authorization?: string; body: string; res: ServerResponse }>()
	const agent = createServer(async (req, res) => {
		let body = ''
		for await (const chunk of req.setEncoding('utf8')) body += chunk
		res.writeHead(200, { 'Content-Type': 'application/x-ndjson' }).flushHeaders()
		opened.resolve({ authorization: req.headers.authorization, body, res })
	})
	agent.listen(5181, '127.0.0.1')
	await once(agent, 'listening')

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

		res.write('{"text":" second"}\n')
		await expect(items.last()).toContainText('First second')

		res.end('{"done":true}\n')
		await expect(field).toBeEnabled()
		await expect(field).toHaveValue('')

		await page.reload()
		await ready(page)
		await expect(items.last()).toContainText('First second')
		await expect(items.nth(-2)).toContainText(question)
	} finally {
		agent.close()
		agent.closeAllConnections()
	}
})
