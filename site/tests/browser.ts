import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import { mkdir, readFile } from 'node:fs/promises'
import { resolve } from 'node:path'
import { chromium, type Page } from 'playwright'
import { llms } from '../src/docs/llms'
import { docs, locate, type Entry } from '../src/docs/nav'
import { buildLlmsFull } from '../src/docs/llms-full'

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

const snapshot = async (page: Page, selector: string) => {
  const clip = (await page.locator(selector).boundingBox())!
  return page.screenshot({ clip, animations: 'disabled' })
}

const moving = async (page: Page, selector: string) => {
  const before = await snapshot(page, selector)
  await page.waitForTimeout(500)
  return !before.equals(await snapshot(page, selector))
}

const check = async (name: string, run: () => Promise<void>) => {
  await run()
  passed.push(name)
}

try {
  const page = await open(1440, 900)
  const routes = ['/', ...docs.map(doc => doc.href)]

  await check('every route renders once, with one h1, its canonical URL and no overflow', async () => {
    const response = await fetch(base + '/api/docs')
    assert.equal(response.status, 200)
    const entries = await response.json() as Entry[]
    assert.equal(entries.filter(entry => entry.example).length, 6)
    assert.deepEqual(entries.filter(entry => !entry.heading).map(entry => entry.href), routes.slice(1))
    for (const path of routes) {
      const response = await page.goto(base + path, { waitUntil: 'networkidle' })
      assert.equal(response?.status(), 200, path)
      await ready(page)
      assert.equal(await page.locator('main h1').count(), 1, path)
      assert.equal(await page.locator('link[rel="canonical"]').getAttribute('href'), 'https://ajo.dev' + (path === '/' ? '/' : path))
      assert.equal(await page.locator('a[href^="/docs"]').count(), 0, path)
      if (path !== '/') {
        const { tech, pages } = locate(path)!.section
        assert.equal(await page.locator('.site-nav [aria-current]').getAttribute('href'), tech.docs)
        assert.deepEqual(await page.locator('.docs-nav-list a').evaluateAll(links => links.map(link => link.getAttribute('href'))), pages.map(doc => doc.href))
        const anchors = await page.locator('.prose :is(h2, h3)[id]').evaluateAll(headings => headings.map(heading => '#' + heading.id))
        const passages = entries.filter(entry => entry.href.startsWith(path + '#'))
        assert.deepEqual(passages.map(entry => entry.href), anchors.map(anchor => path + anchor), `search headings for ${path}`)
      }
      assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), `overflow on ${path}`)
      await page.setViewportSize({ width: 320, height: 720 })
      assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), `overflow at 320px on ${path}`)
      await page.setViewportSize({ width: 1440, height: 900 })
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
    assert.ok(text.includes('URL: https://ajo.dev/technology/server/start'))
    assert.ok(text === await buildLlmsFull(), 'the full text must include every rendered guide and code sample')
  })

  await check('bookmarks reach the same topic and keep the query and fragment', async () => {
    const bookmarks = [
      ['/docs', '/'],
      ['/docs/start', '/technology/kit/start'],
      ['/docs/start/deploy', '/technology/server/start'],
      ...['cloves', 'ui', 'playa'].map(name => ['/docs/packages/' + name, '/technology/ajo/packages/' + name]),
      ...['auth', 'mail'].map(name => ['/docs/packages/' + name, '/technology/kit/packages/' + name]),
      ...routes.filter(path => path.startsWith('/technology/') && !path.includes('/packages/') && !path.endsWith('/start'))
        .map(path => [path.replace('/technology/', '/docs/'), path]),
    ]
    for (const [from, to] of bookmarks) {
      const response = await fetch(base + from + '/?via=readme', { redirect: 'manual' })
      assert.equal(response.status, 308, from)
      assert.equal(response.headers.get('location'), to + '?via=readme', from)
    }
    await page.goto(base + '/docs/kit/routing#segments', { waitUntil: 'networkidle' })
    assert.equal(page.url(), base + '/technology/kit/routing#segments')
    assert.equal(await page.locator('h2:target').getAttribute('id'), 'segments')
    assert.equal((await fetch(base + '/docs/unknown', { redirect: 'manual' })).status, 404)
  })

  await check('unknown routes answer 404 with a way back', async () => {
    const response = await page.goto(base + '/no-such-page', { waitUntil: 'networkidle' })
    assert.equal(response?.status(), 404)
    await ready(page)
    assert.ok(await page.locator('main a[href="/technology/kit/start"]').count())
  })

  await check('client navigation reconciles the page instead of rebuilding it', async () => {
    await page.goto(base + '/technology/kit', { waitUntil: 'networkidle' })
    await ready(page)
    await page.evaluate(() => {
      for (const selector of ['.site-header', '.docs-side', '.docs-nav-list', '.doc', '.site-footer']) {
        (document.querySelector(selector) as HTMLElement & { kept?: boolean }).kept = true
      }
    })
    await page.click('.docs-nav a[href="/technology/kit/start"]')
    await page.waitForFunction(() => document.querySelector('main h1')?.textContent === 'Quick start')
    const kept = await page.evaluate(() => ['.site-header', '.docs-side', '.docs-nav-list', '.doc', '.site-footer']
      .map(selector => (document.querySelector(selector) as HTMLElement & { kept?: boolean })?.kept === true))
    assert.deepEqual(kept, [true, true, true, true, true])
    assert.equal(await page.title(), 'Quick start · Ajo Kit')
    assert.equal(await page.locator('.docs-nav a[aria-current="page"]').innerText(), 'Quick start')
    await page.goBack()
    await page.waitForFunction(() => document.querySelector('main h1')?.textContent === 'Ajo Kit')
  })

  // The scroll position changes before the next animation frame updates the contents indicator.
  const atSection = (view: Page, id: string) => view.waitForFunction(id => {
    const heading = document.getElementById(id)
    if (!heading) return false
    const top = heading.getBoundingClientRect().top
    const header = document.querySelector('.site-header')!.getBoundingClientRect().bottom
    const menu = document.querySelector('.guide-switch')!.getBoundingClientRect().bottom
    return top >= Math.max(header, menu) && top < (menu ? 185 : 140)
      && heading.contains(document.activeElement)
      && document.querySelector('.docs-contents [aria-current]')?.getAttribute('href') === '#' + id
  }, id, { timeout: 5000 })

  await check('search opens with the keyboard and navigates to a section', async () => {
    await page.keyboard.press('Control+k')
    await page.locator('.search-dialog[open] input').fill('stateful component')
    await page.waitForSelector('.search-result')
    await page.keyboard.press('Enter')
    await page.waitForFunction(() => !document.querySelector('.search-dialog[open]'))
    await page.waitForURL('**/technology/ajo/components#stateful')
    await page.getByRole('heading', { level: 1, name: 'Components' }).waitFor()
    await atSection(page, 'stateful')
    assert.equal(await page.locator('.site-nav a[aria-current="page"]').innerText(), 'Ajo')
  })

  await check('the home search opens an experiment in another layer', async () => {
    await page.goto(base + '/', { waitUntil: 'networkidle' })
    await ready(page)
    await page.getByRole('button', { name: 'Search guides and APIs' }).click()
    await page.locator('.shortcuts .search-result').first().waitFor()
    assert.equal(await page.locator('.shortcuts .search-result').count(), 6)
    await page.locator('.search-dialog[open] input').fill('engine one bit')
    await page.locator('.search-result').first().waitFor()
    await page.keyboard.press('Enter')
    await page.waitForURL('**/technology/engine#verify')
    await atSection(page, 'verify')
    assert.equal(await page.locator('main h1').innerText(), 'Ajo Engine')
    assert.equal(await page.locator('.tech-hero .living').count(), 1)
  })

  await check('example shortcuts work from the keyboard before typing', async () => {
    await page.keyboard.press('Control+k')
    await page.locator('.shortcuts .search-result').first().waitFor()
    await page.keyboard.press('ArrowDown')
    await page.keyboard.press('Enter')
    await page.waitForURL('**/technology/ajo/rendering#keys')
    await atSection(page, 'keys')
  })

  const example = page.locator('.experiment')
  const press = (name: string) => example.getByRole('button', { name, exact: true }).click()
  const lesson = async (path: string) => {
    await page.goto(base + '/technology/' + path, { waitUntil: 'networkidle' })
    await ready(page)
    await example.waitFor()
  }

  await check('Ajo preserves local changes until the next render', async () => {
    await lesson('ajo#update')
    const values = () => example.locator('output').allTextContents()
    assert.deepEqual(await values(), ['0', '0'])
    await press('count += 1')
    await press('count += 1')
    assert.deepEqual(await values(), ['2', '0'])
    await page.keyboard.press('Control+k')
    await page.keyboard.press('Escape')
    assert.deepEqual(await values(), ['2', '0'])
    await press('this.next()')
    assert.deepEqual(await values(), ['2', '2'])
    assert.match(await example.innerText(), /Render #2/)
    await press('Reset')
    assert.deepEqual(await values(), ['0', '0'])
    assert.match(await example.innerText(), /Render #1/)
  })

  await check('keyed drafts move with the note while unkeyed drafts stay in place', async () => {
    await lesson('ajo/rendering#keys')
    const beach = example.getByRole('textbox', { name: 'Beach' })
    await beach.first().fill('Swim')
    await beach.last().fill('Swim')
    await press('Swap rows')
    assert.equal(await beach.first().inputValue(), '')
    assert.equal(await beach.last().inputValue(), 'Swim')
    assert.equal(await example.getByRole('textbox', { name: 'Garden' }).first().inputValue(), 'Swim')
    await press('Reset')
    assert.equal(await beach.first().inputValue(), 'Check tides')
    assert.equal(await beach.last().inputValue(), 'Check tides')
  })

  await check('Kit shows which file wins and decodes parameters without navigating', async () => {
    await lesson('kit#match')
    const input = example.getByRole('textbox')
    const selected = example.locator('[data-selected]')
    const result = example.locator('output')
    assert.equal(await selected.innerText(), 'src/notes/[id]/page.tsx')
    await press('/notes/new')
    assert.equal(await selected.innerText(), 'src/notes/new/page.tsx')
    assert.doesNotMatch(await result.innerText(), /req.params/)
    await input.fill('/notes/hello%20world?tab=1')
    assert.match(await result.innerText(), /req.params.id = "hello world"/)
    await press('/notes/42/edit')
    assert.equal(await input.inputValue(), '/notes/42/edit')
    assert.equal(await selected.innerText(), 'src/notes/[...]/page.tsx')
    assert.ok((await result.innerText()).includes(`req.params['*'] = "42/edit"`))
    await press('/login')
    assert.equal(await selected.innerText(), 'src/(account)/login/page.tsx')
    await input.fill('/account/login')
    assert.equal(await selected.count(), 0)
    assert.match(await result.innerText(), /^404/)
    assert.equal(page.url(), base + '/technology/kit#match')
  })

  await check('Kit matches exact live topics and supports emitting two at once', async () => {
    await lesson('kit/live#listeners')
    const running = () => example.locator('tr[data-active] th').allTextContents()
    assert.deepEqual(await running(), ['Note 42'])
    await press('notes')
    assert.deepEqual(await running(), ['All notes'])
    await press('Both')
    assert.deepEqual(await running(), ['All notes', 'Note 42'])
    assert.equal(await example.locator('.emit').textContent(), 'action.emit(["notes","notes:42"])')
  })

  await check('Engine compares real SHA-256 digests and highlights exactly the differing bits', async () => {
    await lesson('engine#verify')
    const hash = (value: string) => createHash('sha256').update(value).digest('hex')
    const result = example.locator('output')
    await example.getByText('Compare SHA-256 hashes').click()
    await example.getByText(/0 of 256/).waitFor()
    assert.deepEqual(await example.locator('code').allTextContents(), [hash('Ajo'), hash('Ajo')])
    await press('Flip case of A')
    await example.getByText(/115 of 256/).waitFor()
    assert.equal(await example.locator('.hash-bits [data-changed]').count(), 115)
    assert.deepEqual(await example.locator('code').allTextContents(), [hash('Ajo'), hash('ajo')])
    assert.match(await result.innerText(), /stop before running/)
    await press('Reset')
    await example.getByText(/0 of 256/).waitFor()
    assert.equal(await example.locator('.hash-bits [data-changed]').count(), 0)
    assert.match(await result.innerText(), /passes/)
  })

  await check('Server keeps the migrated schema on success, recovery or failure', async () => {
    await lesson('server#rollback')
    const release = () => example.locator('.release strong').allTextContents()
    assert.deepEqual(await release(), ['v1 running', 'id, text'])
    await press('Simulate deploy')
    assert.deepEqual(await release(), ['v2 starting', 'id, text, color'])
    await press('No response')
    assert.deepEqual(await release(), ['v1 restarting', 'id, text, color'])
    await press('Responds')
    assert.deepEqual(await release(), ['v1 running', 'id, text, color'])
    assert.match(await example.innerText(), /Deploy failed/)
    await press('Reset')
    await press('Simulate deploy')
    await press('Responds')
    assert.deepEqual(await release(), ['v2 running', 'id, text, color'])
    await press('Reset')
    await press('Simulate deploy')
    await press('No response')
    await press('No response')
    assert.deepEqual(await release(), ['Unavailable', 'id, text, color'])
    assert.match(await example.innerText(), /Inspect the host logs/)
  })

  await check('guides stay readable on a small screen without JavaScript', async () => {
    const staticPage = await browser.newPage({ javaScriptEnabled: false, viewport: { width: 360, height: 760 } })
    try {
      await staticPage.goto(base + '/technology/kit', { waitUntil: 'networkidle' })
      assert.equal(await staticPage.locator('.site-nav a:visible').count(), 4)
      assert.ok(await staticPage.locator('.docs-nav').isVisible())
      assert.ok(await staticPage.locator('.experiment').isHidden())
      await staticPage.click('.docs-nav a[href="/technology/kit/start"]')
      await staticPage.waitForURL('**/technology/kit/start')
      assert.match(await staticPage.locator('.prose').innerText(), /pnpm create ajo notes/)
    } finally {
      await staticPage.close()
    }
  })

  await check('the live component on the landing page responds', async () => {
    await page.goto(base + '/', { waitUntil: 'networkidle' })
    await ready(page)
    await page.click('.demo-lanterns button')
    await page.click('.demo-lanterns button')
    assert.equal(await page.locator('.demo-lanterns .lit').count(), 2)
    assert.match(await page.locator('.demo-lanterns p').innerText(), /^2 of 5/)
  })

  await check('the drawing itself handles keys, dragging and clicks, even with reduced motion', async () => {
    await page.goto(base + '/', { waitUntil: 'networkidle' })
    await ready(page)
    const image = page.locator('.hero .living[data-model]')
    await image.waitFor()
    const split = () => image.getAttribute('aria-valuenow')
    assert.equal(await page.locator('.study :is(figcaption, input, button)').count(), 0)
    assert.equal(await image.getAttribute('aria-label'), 'Lighthouse geometry')
    assert.equal(await split(), '50')
    assert.ok(!(await moving(page, '.hero .living')), 'the drawing and calculations stay still')
    const half = await snapshot(page, '.hero .living')
    await image.press('ArrowRight')
    assert.equal(await split(), '51')
    await image.press('ArrowLeft')
    assert.equal(await split(), '50')
    await image.press('Home')
    assert.equal(await split(), '0')
    const paint = await snapshot(page, '.hero .living')
    assert.ok(!half.equals(paint), 'the poster takes over at zero')
    await image.press('End')
    assert.equal(await split(), '100')
    const model = await snapshot(page, '.hero .living')
    assert.ok(!model.equals(paint) && !model.equals(half), 'the model replaces the poster')
    const box = (await image.boundingBox())!
    await page.mouse.move(box.x + box.width * 0.8, box.y + box.height / 2)
    await page.mouse.down()
    await page.mouse.move(box.x + box.width * 0.5, box.y + box.height / 2, { steps: 6 })
    const dragged = Number(await split())
    assert.ok(dragged > 50 && dragged < 60, 'dragging back reveals part of the painting')
    await page.keyboard.press('Escape')
    await page.mouse.up()
    assert.equal(await split(), '100', 'canceling restores the previous split')
    await page.mouse.click(box.x + box.width * 0.1, box.y + box.height / 2)
    assert.equal(await split(), '0')
    await page.mouse.click(box.x + box.width * 0.9, box.y + box.height / 2)
    assert.equal(await split(), '100')
    await page.mouse.move(box.x + box.width / 2, box.y + box.height / 2)
    await page.mouse.down()
    await page.mouse.move(box.x + box.width * 0.3, box.y + box.height / 2)
    await page.mouse.move(box.x + box.width / 2, box.y + box.height / 2)
    await page.mouse.up()
    assert.equal(await split(), '100', 'returning to the start of a drag is not a tap')
  })

  await check('the poster works before JavaScript and the model works without WebGL', async () => {
    const html = await browser.newPage({ javaScriptEnabled: false, colorScheme: 'light' })
    await html.goto(base + '/', { waitUntil: 'networkidle' })
    const poster = html.locator('.hero img:visible')
    assert.equal(await poster.getAttribute('src'), '/art/server-day.webp')
    assert.equal(await poster.evaluate(img => (img as HTMLImageElement).naturalWidth), 880)
    assert.equal(await html.locator('.hero .living').getAttribute('role'), 'img')
    assert.equal(await html.locator('.hero .living').getAttribute('tabindex'), null)
    await html.context().close()

    const drawing = await open(390, 844, 'light', 'no-preference')
    await drawing.addInitScript(() => {
      const get = HTMLCanvasElement.prototype.getContext
      HTMLCanvasElement.prototype.getContext = new Proxy(get, {
        apply(target, canvas, args) { return args[0] === 'webgl2' ? null : Reflect.apply(target, canvas, args) },
      })
    })
    await drawing.goto(base + '/', { waitUntil: 'networkidle' })
    await ready(drawing)
    const image = drawing.locator('.hero .living[data-model]')
    await image.press('Home')
    const paint = await snapshot(drawing, '.hero .living')
    await image.press('End')
    assert.ok(!paint.equals(await snapshot(drawing, '.hero .living')))
    assert.equal(await drawing.locator('.hero .study :is(input, button)').count(), 0)
    await drawing.context().close()
  })

  await check('living paintings wake on hover, loop in heroes and settle back to rest', async () => {
    const lively = await open(1440, 900, 'dark', 'no-preference')
    await lively.goto(base + '/', { waitUntil: 'networkidle' })
    await ready(lively)
    await lively.waitForSelector('.hero .living[data-model] canvas[data-ready]')
    await lively.waitForSelector('.hero [aria-valuetext="50% geometry"]')
    assert.ok(await moving(lively, '.hero .living'), 'the lamp turns on its own')
    assert.equal(await lively.locator('.hero .study :is(input, button)').count(), 0)
    await lively.emulateMedia({ reducedMotion: 'reduce' })
    await lively.waitForSelector('.hero canvas[data-ready]', { state: 'detached' })
    assert.ok(!(await moving(lively, '.hero .living')), 'a change in motion preference stops the animation')
    await lively.emulateMedia({ reducedMotion: 'no-preference' })
    await lively.waitForSelector('.hero canvas[data-ready]')
    assert.ok(await moving(lively, '.hero .living'), 'animation becomes available again')
    await lively.locator('.shore').scrollIntoViewIfNeeded()
    await lively.waitForSelector('.seaside canvas[data-ready]')
    assert.equal(await lively.locator('.seaside button').count(), 0)
    assert.ok(await moving(lively, '.shore'), 'the closing scene moves on its own')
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
    await lively.waitForSelector('.tech-hero [aria-valuetext="62% geometry"]')
    assert.equal(await lively.locator('.tech-hero .study :is(input, button)').count(), 0)
    assert.ok(await moving(lively, '.tech-hero .living'), 'the technology hero loops on its own')
    await lively.evaluate(() => {
      for (const canvas of document.querySelectorAll('.tech-hero canvas')) canvas.setAttribute('data-previous', '')
    })
    await lively.click('.site-nav a[href="/technology/engine"]')
    await lively.waitForSelector('.tech-hero .living img[src="/art/engine.webp"]')
    await lively.waitForSelector('.tech-hero .living canvas[data-ready]')
    assert.equal(await lively.locator('canvas[data-previous]').count(), 0, 'the previous scene is released')
    assert.equal(await lively.locator('.living-paint canvas').count(), 1)
    assert.equal(await lively.locator('canvas.model').count(), 1)
    await lively.context().close()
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
    await lively.locator('.shore').scrollIntoViewIfNeeded()
    await lively.waitForSelector('.seaside canvas[data-ready]')
    assert.equal(days.length, 0, 'a night visit does not load the day')
    const poster = () => lively.evaluate(() => [...document.querySelectorAll('.seaside img[data-asset="hero-sea"]')].find(img => img.getClientRects().length)?.getAttribute('src'))
    assert.equal(await poster(), '/art/hero-sea.webp')
    await lively.click('.theme-toggle')
    await lively.waitForSelector('.seaside-far[data-turn="day"]')
    assert.equal(await poster(), '/art/hero-sea-day.webp')
    await lively.waitForFunction(() => getComputedStyle(document.documentElement).getPropertyValue('--wall-1') === 'rgb(243, 238, 227)', null, { timeout: 8000 })
    assert.ok(days.some(url => url.includes('/art/hero-sea-day/')), 'the scene loads its day layers')
    await lively.context().close()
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
    for (const path of ['/', '/technology/kit/start', '/technology/server/start', '/technology/server/deploy', '/technology/server']) {
      await phone.goto(base + path, { waitUntil: 'networkidle' })
      await ready(phone)
      assert.ok(await phone.evaluate(() => document.documentElement.scrollWidth <= innerWidth), `overflow on ${path}`)
    }
    await phone.click('.menu-button')
    await phone.click('.sheet-nav a[href="/technology/kit"]')
    await phone.waitForFunction(() => location.pathname === '/technology/kit' && !document.querySelector('.sheet[open]'))
    await phone.click('.docs-menu')
    assert.equal(await phone.locator('.docs-menu').getAttribute('aria-expanded'), 'true')
    await phone.keyboard.press('Escape')
    assert.equal(await phone.locator('.docs-menu').getAttribute('aria-expanded'), 'false')
    await phone.click('.docs-menu')
    await phone.click('.docs-nav a[href="/technology/kit/routing"]')
    await phone.waitForURL('**/technology/kit/routing')
    await phone.getByRole('heading', { name: 'Routing', exact: true }).waitFor()
    assert.equal(await phone.locator('.docs-menu').getAttribute('aria-expanded'), 'false')
    await phone.screenshot({ path: `${output}/phone-docs.png` })
    await phone.click('.docs-jump')
    await phone.click('.docs-contents [href="#segments"]')
    await phone.waitForURL('**/technology/kit/routing#segments')
    await atSection(phone, 'segments')
    assert.equal(await phone.locator('.docs-jump').getAttribute('aria-expanded'), 'false')
    assert.equal(await phone.locator('.docs-contents [aria-current]').getAttribute('href'), '#segments')
    await phone.click('.docs-menu')
    await phone.click('.docs-jump')
    assert.ok(await phone.locator('.docs-nav').isHidden())
    await phone.keyboard.press('Escape')
    assert.equal(await phone.evaluate(() => document.activeElement?.className), 'docs-jump')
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
