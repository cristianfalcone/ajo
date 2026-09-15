import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import test from 'node:test'
import { render } from 'ajo/html'
import { documents, guides, technologies } from '../src/content'
import { search } from '../src/search'
import Home from '../src/page'
import Guide from '../src/docs/[slug]/page'
import { metadata } from '../src/head'

test('all public guide routes and on-page links have unique destinations', () => {
  const routes = new Set(['/', '/docs', ...technologies.map(item => `/technology/${item.slug}`), ...guides.map(item => `/docs/${item.slug}`)])
  assert.equal(routes.size, 17)
  for (const guide of guides) {
    assert.equal(new Set(guide.sections.map(section => section.id)).size, guide.sections.length)
    assert.ok(guide.sections.length >= 3)
    for (const section of guide.sections) for (const link of section.links ?? []) {
      if (!link.href.startsWith('/')) continue
      const [path, fragment] = link.href.split('#')
      assert.ok(routes.has(path), link.href)
      if (fragment) assert.ok(guides.find(item => `/docs/${item.slug}` === path)?.sections.some(item => item.id === fragment), link.href)
    }
  }
  const sitemap = readFileSync(new URL('../public/sitemap.xml', import.meta.url), 'utf8')
  const locations = [...sitemap.matchAll(/<loc>https:\/\/ajo\.dev([^<]*)<\/loc>/g)].map(match => match[1])
  assert.deepEqual(new Set(locations), routes)
})

test('search handles whitespace, case, multiple words and unmatched input', () => {
  const index = documents()
  assert.equal(search(index, '   ').length, 11)
  assert.ok(search(index, ' SQlite ').some(item => item.slug === 'data'))
  assert.ok(search(index, 'scoped TOKENS').some(item => item.slug === 'auth'))
  assert.equal(search(index, 'sqlite definitely-not-an-ajo-term').length, 0)
  assert.equal(search(index, '<script>alert(1)</script>').length, 0)
})

test('landing and guides render useful content before browser JavaScript', () => {
  const landing = render(<Home data={{ technologies }} params={{}} loading={false} />)
  assert.match(landing, /Small pieces\./)
  assert.match(landing, /\/images\/layers.webp/)
  assert.match(landing, /aria-label="Platform layers"/)
  for (const tech of technologies) assert.ok(landing.includes(`/technology/${tech.slug}`))
  for (const guide of guides) {
    const html = render(<Guide data={{ guide }} params={{ slug: guide.slug }} loading={false} />)
    assert.match(html, /<h1/)
    assert.ok(html.includes(guide.title))
    assert.ok(html.includes('aria-label="On this page"'))
    for (const section of guide.sections) assert.ok(html.includes(`id="${section.id}"`))
  }
})

test('documentation code is escaped as text and keeps real line breaks', () => {
  const guide = guides.find(item => item.slug === 'getting-started')!
  const html = render(<Guide data={{ guide }} params={{}} loading={false} />)
  assert.match(html, /(?:&lt;|&#60;)script/)
  assert.ok(!html.includes('<script src="/src/client"'))
  assert.ok(guide.sections[0].code?.text.includes('\ncd hello-ajo\n'))
})

test('page metadata uses one canonical URL and a specific description', () => {
  const head = metadata('Routes · Ajo Docs', 'Build your first route.', '/docs/kit')
  assert.equal(head.title, 'Routes · Ajo Docs')
  assert.deepEqual(head.link, [{ rel: 'canonical', href: 'https://ajo.dev/docs/kit' }])
  assert.ok(head.meta?.some(item => 'name' in item && item.name === 'description' && item.content === 'Build your first route.'))
})
