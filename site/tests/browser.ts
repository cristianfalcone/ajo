import assert from 'node:assert/strict'
import { mkdir, readFile, writeFile } from 'node:fs/promises'
import { resolve } from 'node:path'
import { chromium } from 'playwright'
import { guides, technologies } from '../src/content'

const base = process.env.AJO_SITE_URL ?? 'http://127.0.0.1:5173'
const output = resolve(process.env.AJO_SITE_EVIDENCE ?? '.tmp/browser-results')
const state = process.env.AJO_BROWSER_STATE
await mkdir(output, { recursive: true })
const browser = state
  ? await chromium.connect(JSON.parse(await readFile(state, 'utf8')).wsEndpoint)
  : await chromium.launch()
const record: Record<string, unknown> = { base, browser: browser.version(), checks: [] }
const checks: string[] = []
const errors: string[] = []
try {
  const context = await browser.newContext({ viewport: { width: 1440, height: 1000 }, reducedMotion: 'reduce' })
  const page = await context.newPage()
  page.on('pageerror', error => errors.push(error.message))
  page.on('response', response => { if (response.status() >= 500) errors.push(`${response.status()} ${response.url()}`) })
  const ready = async () => {
    await page.waitForFunction(() => document.documentElement.dataset.ajoReady === 'true')
    await page.evaluate(() => document.fonts.ready)
  }
  const settled = async () => page.evaluate(async () => {
    let previous = scrollY, stable = 0
    for (let frame = 0; frame < 300; frame++) {
      await new Promise(requestAnimationFrame)
      stable = Math.abs(scrollY - previous) < .2 ? stable + 1 : 0
      previous = scrollY
      if (stable >= 12) return
    }
    throw new Error('Navigation scroll did not settle')
  })
  const anchor = async (id: string) => {
    await settled()
    const position = await page.evaluate(id => ({
      top: document.getElementById(id)?.getBoundingClientRect().top,
      end: Math.abs(scrollY - (document.documentElement.scrollHeight - innerHeight)) < 2,
      viewport: innerHeight,
    }), id)
    assert.ok(position.top !== undefined && position.top > -1 &&
      (position.top < 100 || (position.end && position.top < position.viewport)),
      `Anchor should reach the top or the document scroll limit: ${JSON.stringify(position)}`)
  }
  const routes = [
    ['/', 'Small pieces.'], ['/docs', 'Make something'],
    ...technologies.map(item => [`/technology/${item.slug}`, item.name]),
    ...guides.map(item => [`/docs/${item.slug}`, item.title]),
  ]
  for (const [path, heading] of routes) {
    const response = await page.goto(base + path, { waitUntil: 'networkidle' })
    assert.equal(response?.status(), 200, path)
    await ready()
    assert.equal(await page.locator('main h1').count(), 1, path)
    assert.ok((await page.locator('main h1').innerText()).includes(heading), path)
    assert.equal(await page.locator('link[rel="canonical"]').getAttribute('href'), 'https://ajo.dev' + path)
    assert.equal(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), true, path)
  }
  checks.push('All 17 routes: HTTP 200, one heading, hydration, canonical metadata and no desktop overflow')
  await page.goto(base, { waitUntil: 'networkidle' })
  await ready()
  assert.equal(await page.evaluate(() => getComputedStyle(document.body).backgroundColor), 'rgb(33, 30, 27)')
  assert.equal(await page.evaluate(() => getComputedStyle(document.documentElement).scrollBehavior), 'auto')
  for (const image of await page.locator('img').all()) await image.evaluate((image: HTMLImageElement) => image.decode())
  await page.screenshot({ path: resolve(output, 'desktop-review.jpg'), type: 'jpeg', quality: 70 })
  await page.keyboard.press('Tab')
  assert.equal(await page.evaluate(() => document.activeElement?.textContent), 'Skip to content')
  await page.keyboard.press('Enter')
  assert.equal(await page.evaluate(() => document.activeElement?.id), 'main')
  checks.push('Visible styles and artwork, reduced motion and keyboard skip link')
  await page.evaluate(() => { document.documentElement.dataset.navigationProof = 'same-document' })
  await page.getByRole('link', { name: 'Read the docs', exact: false }).click()
  await page.waitForURL('**/docs')
  await page.getByRole('searchbox').waitFor()
  assert.equal(await page.evaluate(() => document.documentElement.dataset.navigationProof), 'same-document')
  await page.waitForFunction(() => document.title === 'Documentation · Ajo')
  await page.getByRole('searchbox').fill('sqlite')
  assert.ok(await page.locator('.guide-card').count() > 0)
  await page.locator('.guide-card').filter({ hasText: 'Data that stays in sync' }).click()
  await page.waitForURL('**/docs/data')
  await page.waitForFunction(() => document.title === 'Data that stays in sync · Ajo Docs')
  assert.equal(await page.title(), 'Data that stays in sync · Ajo Docs')
  await page.goBack()
  await page.waitForURL('**/docs')
  await page.waitForFunction(() => document.title === 'Documentation · Ajo')
  await page.getByRole('searchbox').fill('a-term-that-does-not-exist')
  await page.getByRole('button', { name: 'Show all guides' }).click()
  assert.equal(await page.locator('.guide-card').count(), guides.length)
  await page.screenshot({ path: resolve(output, 'docs-desktop.png'), fullPage: true })
  checks.push('Client navigation without document reload, specific titles, local search, empty state and history')
  await page.goto(base + '/docs/getting-started', { waitUntil: 'networkidle' })
  await ready()
  await context.grantPermissions(['clipboard-read', 'clipboard-write'])
  await page.getByRole('button', { name: 'Copy Terminal', exact: true }).first().click()
  await page.locator('.copy-status').filter({ hasText: 'Copied' }).waitFor()
  assert.ok((await page.evaluate(() => navigator.clipboard.readText())).includes('mkdir hello-ajo\n'))
  await page.locator('.contents').getByRole('link', { name: 'Write a page' }).click()
  assert.equal(new URL(page.url()).hash, '#page')
  await page.locator('#page').waitFor({ state: 'visible' })
  await anchor('page')
  await page.screenshot({ path: resolve(output, 'guide-desktop.png'), fullPage: true })
  checks.push('Clipboard retains real newlines; guide table-of-contents anchors resolve after scroll settles')
  await page.goto(base + '/docs/engine', { waitUntil: 'networkidle' })
  await ready()
  await page.getByRole('link', { name: 'Persistent data configuration', exact: true }).click()
  await page.waitForURL('**/docs/data#production')
  await page.waitForFunction(() => document.title === 'Data that stays in sync · Ajo Docs')
  await anchor('production')
  await page.goBack()
  await page.waitForURL('**/docs/engine')
  await page.waitForFunction(() => document.title === 'Build, seal and run · Ajo Docs')
  await settled()
  assert.equal(await page.evaluate(() => scrollY), 0)
  await page.goForward()
  await page.waitForURL('**/docs/data#production')
  await page.waitForFunction(() => document.title === 'Data that stays in sync · Ajo Docs')
  await anchor('production')
  checks.push('Cross-guide fragment links and back/forward restore their intended destinations')
  for (const path of ['/missing-page', '/docs/missing-guide', '/technology/missing-layer']) {
    const response = await page.goto(base + path, { waitUntil: 'networkidle' })
    assert.equal(response?.status(), 404, path)
    assert.match(await page.locator('main').innerText(), /not found/i)
  }
  checks.push('Unknown page, guide and technology return HTTP 404 with useful navigation')
  for (const width of [390, 320, 768]) {
    await page.setViewportSize({ width, height: 844 })
    for (const [path, label] of [['/', 'home'], ['/docs', 'docs'], ['/docs/getting-started', 'guide'], ['/technology/engine', 'technology']]) {
      const response = await page.goto(base + path, { waitUntil: 'networkidle' })
      assert.equal(response?.status(), 200)
      await ready()
      assert.equal(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), true, `${width}px ${path}`)
      if (width === 390) await page.screenshot({ path: resolve(output, `${label}-mobile.jpg`), type: 'jpeg', quality: 70 })
      if (path === '/docs') {
        assert.equal(await page.locator('.mobile-docs').getAttribute('open'), null)
        await page.locator('.mobile-docs summary').click()
        await page.locator('.mobile-docs').getByRole('link', { name: 'Authentication and access' }).click()
        await page.waitForURL('**/docs/auth')
        await page.waitForFunction(() => document.title === 'Authentication and access · Ajo Docs')
        assert.match(await page.locator('h1').innerText(), /Authentication/)
      }
    }
  }
  checks.push('320px, 390px and 768px layouts: no horizontal overflow; mobile documentation menu works')
  await context.close()
  const inert = await browser.newContext({ javaScriptEnabled: false, viewport: { width: 1440, height: 1000 } })
  const raw = await inert.newPage()
  for (const path of ['/', '/docs/getting-started']) {
    const response = await raw.goto(base + path)
    assert.equal(response?.status(), 200)
    assert.ok((await raw.locator('main').innerText()).length > 200)
  }
  await inert.close()
  checks.push('Landing and guide content available with JavaScript disabled')
  assert.deepEqual(errors, [])
  record.status = 'PASS'
} catch (error) {
  record.status = 'FAIL'
  record.error = error instanceof Error ? error.stack : String(error)
  throw error
} finally {
  record.checks = checks
  record.errors = errors
  await writeFile(resolve(output, 'receipt.json'), JSON.stringify(record, null, 2) + '\n')
  await browser.close()
  console.log(JSON.stringify(record, null, 2))
}
