import { fileURLToPath } from 'node:url'
import { chromium } from 'playwright'

// Render the same type, lighting and projection as the first screen of the site.
const browser = await chromium.launch()
try {
  const page = await browser.newPage({ viewport: { width: 1200, height: 630 }, colorScheme: 'dark', reducedMotion: 'reduce' })
  await page.goto(process.env.AJO_SITE_URL ?? 'http://127.0.0.1:5173', { waitUntil: 'networkidle' })
  const hero = page.locator('.hero')
  await hero.locator('[aria-valuetext="50% geometry"]').waitFor()
  await page.addStyleTag({ content: `
    .site-header, .hero .actions, .hero .eyebrow { display: none; }
    .hero { padding: 0; }
    .hero-grid { min-height: 630px; padding: 0 70px; }
    .hero-art { width: 115%; }
    .hero h1 { font-size: 78px; margin-block: 50px 28px; }
    .hero .lead { font-size: 22px; line-height: 1.5; }
    .brand .logo { width: 75px; }
  ` })
  await page.evaluate(async () => {
    document.querySelector('.hero-copy').prepend(document.querySelector('.brand'))
    await document.fonts.ready
    window.scrollTo({ top: 0, behavior: 'instant' })
  })
  await hero.screenshot({ path: fileURLToPath(new URL('../../public/og.jpg', import.meta.url)), type: 'jpeg', quality: 92 })
} finally {
  await browser.close()
}
