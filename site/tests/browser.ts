import assert from 'node:assert/strict'
import { mkdir, readFile } from 'node:fs/promises'
import { resolve } from 'node:path'
import { chromium, type Page } from 'playwright'
import { llms } from '../src/docs/llms'
import { docs } from '../src/docs/nav'
import { technologies } from '../src/platform'

const base = process.env.AJO_SITE_URL ?? 'http://127.0.0.1:5173'
const output = resolve(process.env.AJO_SITE_EVIDENCE ?? '.tmp/browser-results')
await mkdir(output, { recursive: true })

// A browser is found through a CDP endpoint, a Playwright server state file, or a local launch.
const browser = process.env.AJO_BROWSER_CDP
  ? await chromium.connectOverCDP(process.env.AJO_BROWSER_CDP)
  : process.env.AJO_BROWSER_STATE
    ? await chromium.connect(JSON.parse(await readFile(process.env.AJO_BROWSER_STATE, 'utf8')).wsEndpoint)
    : await chromium.launch()

const errors: string[] = []
const passed: string[] = []

const open = async (width: number, height: number, scheme: 'light' | 'dark' = 'dark', reducedMotion: 'reduce' | 'no-preference' = 'reduce') => {
  const context = await browser.newContext({ viewport: { width, height }, colorScheme: scheme, reducedMotion })
  const page = await context.newPage()
  page.on('pageerror', error => errors.push(`${page.url()}: ${error.message}`))
  page.on('response', response => { if (response.status() >= 500) errors.push(`${response.status()} ${response.url()}`) })
  return page
}

const ready = (page: Page) => page.waitForFunction(() => document.documentElement.dataset.ajoReady === 'true')

const check = async (name: string, run: () => Promise<void>) => {
  await run()
  passed.push(name)
}

try {
  const page = await open(1440, 900)
  const routes = ['/', ...technologies.map(tech => `/technology/${tech.slug}`), ...docs.map(doc => doc.href)]

  await check('every route renders once, with one h1, its canonical URL and no overflow', async () => {
    for (const path of routes) {
      const response = await page.goto(base + path, { waitUntil: 'networkidle' })
      assert.equal(response?.status(), 200, path)
      await ready(page)
      assert.equal(await page.locator('main h1').count(), 1, path)
      assert.equal(await page.locator('link[rel="canonical"]').getAttribute('href'), 'https://ajo.dev' + (path === '/' ? '/' : path))
      assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), `overflow on ${path}`)
    }
  })

  await check('llms.txt and llms-full.txt are served as text from the documentation registry', async () => {
    const response = await fetch(base + '/llms.txt')
    assert.equal(response.status, 200)
    assert.equal(response.headers.get('content-type'), 'text/plain; charset=utf-8')
    assert.equal(await response.text(), llms)

    const full = await fetch(base + '/llms-full.txt')
    assert.equal(full.status, 200)
    assert.equal(full.headers.get('content-type'), 'text/plain; charset=utf-8')
    const text = await full.text()
    assert.ok(text.startsWith(llms.trimEnd()))
    assert.ok(text.includes('URL: https://ajo.dev/docs/start/deploy'))
  })

  await check('unknown routes answer 404 with a way back', async () => {
    const response = await page.goto(base + '/no-such-page', { waitUntil: 'networkidle' })
    assert.equal(response?.status(), 404)
    await ready(page)
    assert.ok(await page.locator('main a[href="/docs"]').count())
  })

  await check('client navigation reconciles the page instead of rebuilding it', async () => {
    await page.goto(base + '/docs', { waitUntil: 'networkidle' })
    await ready(page)
    await page.evaluate(() => {
      for (const selector of ['.site-header', '.docs-side', '.docs-nav-list', '.doc', '.site-footer']) {
        (document.querySelector(selector) as HTMLElement & { kept?: boolean }).kept = true
      }
    })
    await page.click('.docs-nav a[href="/docs/start"]')
    await page.waitForFunction(() => document.querySelector('main h1')?.textContent === 'Quick start')
    const kept = await page.evaluate(() => ['.site-header', '.docs-side', '.docs-nav-list', '.doc', '.site-footer']
      .map(selector => (document.querySelector(selector) as HTMLElement & { kept?: boolean })?.kept === true))
    assert.deepEqual(kept, [true, true, true, true, true])
    assert.equal(await page.title(), 'Quick start · Ajo docs')
    assert.equal(await page.locator('.docs-nav a[aria-current="page"]').innerText(), 'Quick start')
    await page.goBack()
    await page.waitForFunction(() => document.querySelector('main h1')?.textContent === 'Introduction')
  })

  await check('search opens with the keyboard and navigates to a section', async () => {
    await page.keyboard.press('Control+k')
    await page.locator('.search-dialog[open] input').fill('stateful component')
    await page.waitForSelector('.search-result')
    await page.keyboard.press('Enter')
    await page.waitForFunction(() => !document.querySelector('.search-dialog[open]'))
    assert.notEqual(new URL(page.url()).pathname, '/docs')
  })

  await check('the live component on the landing page responds', async () => {
    await page.goto(base + '/', { waitUntil: 'networkidle' })
    await ready(page)
    await page.click('.demo-lanterns button')
    await page.click('.demo-lanterns button')
    assert.equal(await page.locator('.demo-lanterns .lit').count(), 2)
    assert.match(await page.locator('.demo-lanterns p').innerText(), /^2 of 5/)
  })

  await check('living paintings wake on hover, loop in chapter heroes and settle back to rest', async () => {
    const lively = await open(1440, 900, 'dark', 'no-preference')
    const moving = async (target: Page, selector: string) => {
      const clip = (await target.locator(selector).boundingBox())!
      const shot = () => target.screenshot({ clip, animations: 'disabled' })
      const before = await shot()
      await target.waitForTimeout(500)
      return !before.equals(await shot())
    }
    await lively.goto(base + '/', { waitUntil: 'networkidle' })
    await ready(lively)
    // The home page's scene is always alive while it is on screen.
    await lively.waitForSelector('.seaside canvas[data-ready]')
    assert.ok(await moving(lively, '.hero'), 'the night by the sea moves on its own')
    await lively.locator('#ajo .living').scrollIntoViewIfNeeded()
    await lively.locator('#ajo .living').hover()
    await lively.waitForSelector('#ajo .living canvas[data-ready]')
    await lively.waitForTimeout(1200)
    assert.ok(await moving(lively, '#ajo .living'), 'moves while hovered')
    await lively.mouse.move(1, 1)
    await lively.waitForTimeout(4500)
    assert.ok(!(await moving(lively, '#ajo .living')), 'settles after the pointer leaves')
    await lively.goto(base + '/technology/ajo', { waitUntil: 'networkidle' })
    await ready(lively)
    await lively.waitForSelector('.tech-hero .living canvas[data-ready]')
    assert.ok(await moving(lively, '.tech-hero .living'), 'the chapter hero loops on its own')
    // Another chapter reuses the page but not the painting: its canvas is new and draws its own scene.
    await lively.evaluate(() => { (document.querySelector('.tech-hero canvas') as HTMLCanvasElement & { previous?: boolean }).previous = true })
    await lively.click('.site-nav a[href="/technology/engine"]')
    await lively.waitForSelector('.tech-hero .living img[src="/art/engine.webp"]')
    await lively.waitForSelector('.tech-hero .living canvas[data-ready]')
    assert.equal(await lively.evaluate(() => (document.querySelector('.tech-hero canvas') as HTMLCanvasElement & { previous?: boolean }).previous), undefined)
    assert.equal(await lively.locator('canvas').count(), 1, 'the previous painting is released')
    await page.goto(base + '/technology/ajo', { waitUntil: 'networkidle' })
    await ready(page)
    await page.waitForTimeout(1500)
    assert.equal(await page.locator('.tech-hero .living canvas[data-ready]').count(), 0, 'reduced motion keeps the painting still')
  })

  await check('the sea turns from night to day with the theme, and its day layers load only then', async () => {
    const lively = await open(1440, 900, 'dark', 'no-preference')
    // (hidden posters are lazy, so CSS keeps them from loading; this counts the scene's own layers)
    const days: string[] = []
    lively.on('request', request => { if (/\/art\/[\w-]+-day\//.test(request.url())) days.push(request.url()) })
    await lively.goto(base + '/', { waitUntil: 'networkidle' })
    await ready(lively)
    await lively.waitForSelector('.seaside canvas[data-ready]')
    assert.equal(days.length, 0, 'a night visit does not load the day')
    const poster = () => lively.evaluate(() => [...document.querySelectorAll('.seaside img[data-asset="hero-sea"]')].find(img => img.getClientRects().length)?.getAttribute('src'))
    assert.equal(await poster(), '/art/hero-sea.webp')
    await lively.click('.theme-toggle')
    await lively.waitForSelector('.seaside-far[data-turn="day"]')
    assert.equal(await poster(), '/art/hero-sea-day.webp')
    await lively.waitForFunction(() => getComputedStyle(document.documentElement).getPropertyValue('--wall-1') === 'rgb(243, 238, 227)', null, { timeout: 8000 })
    assert.ok(days.some(url => url.includes('/art/hero-sea-day/')), 'the scene loads its day layers')
  })

  await check('the theme choice is kept across visits', async () => {
    const before = await page.evaluate(() => document.documentElement.classList.contains('light'))
    await page.click('.theme-toggle')
    await page.reload({ waitUntil: 'networkidle' })
    await ready(page)
    assert.notEqual(await page.evaluate(() => document.documentElement.classList.contains('light')), before)
    await page.evaluate(() => localStorage.removeItem('theme'))
  })

  await check('a theme chosen in another tab leaves the toggle matching this page', async () => {
    const tab = await open(1440, 900, 'light')
    const other = await tab.context().newPage()
    for (const each of [tab, other]) {
      await each.goto(base + '/', { waitUntil: 'networkidle' })
      await ready(each)
    }
    const state = () => tab.evaluate(() => ({
      dark: document.documentElement.classList.contains('dark'),
      pressed: document.querySelector('.theme-toggle')?.getAttribute('aria-pressed'),
    }))
    const wall = await tab.evaluate(() => getComputedStyle(document.documentElement).getPropertyValue('--wall-1'))
    await other.click('.theme-toggle')
    await tab.waitForTimeout(300)
    assert.deepEqual(await state(), { dark: false, pressed: 'false' }, 'the storage event leaves the toggle as the page shows')
    await tab.click('.theme-toggle')
    // one click turns the visible theme: the wall starts its turn toward night
    await tab.waitForFunction(from => getComputedStyle(document.documentElement).getPropertyValue('--wall-1') !== from, wall, { timeout: 8000 })
    assert.deepEqual(await state(), { dark: true, pressed: 'true' })
    await tab.context().close()
  })

  const phone = await open(390, 844, 'light')
  await check('phones get a menu, no horizontal scroll and a closing sheet', async () => {
    // The deploy guides have the longest inline commands, which must wrap on a phone.
    for (const path of ['/', '/docs/start', '/docs/start/deploy', '/docs/server/deploy', '/technology/server']) {
      await phone.goto(base + path, { waitUntil: 'networkidle' })
      await ready(phone)
      assert.ok(await phone.evaluate(() => document.documentElement.scrollWidth <= innerWidth), `overflow on ${path}`)
    }
    await phone.click('.menu-button')
    await phone.click('.sheet-nav a[href="/docs"]')
    await phone.waitForFunction(() => location.pathname === '/docs' && !document.querySelector('.sheet[open]'))
    await phone.screenshot({ path: `${output}/phone-docs.png` })
  })

  await check('keyboard users can skip to the content', async () => {
    await page.goto(base + '/', { waitUntil: 'networkidle' })
    await ready(page)
    await page.keyboard.press('Tab')
    assert.equal(await page.evaluate(() => document.activeElement?.textContent), 'Skip to content')
  })

  await page.screenshot({ path: `${output}/landing.png` })
} finally {
  await browser.close()
}

assert.deepEqual(errors, [])
console.log(`${passed.length} browser checks passed against ${base}`)
for (const name of passed) console.log(`  ✓ ${name}`)
