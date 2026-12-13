import assert from 'node:assert/strict'
import { existsSync, readdirSync, readFileSync } from 'node:fs'
import test from 'node:test'
import type { Stateless } from 'ajo'
import { render } from 'ajo/html'
import { docs, locate, sections } from '../src/docs/nav'
import { llms } from '../src/docs/llms'
import { buildLlmsFull } from '../src/docs/llms-full'
import { excerpt, rank } from '../src/docs/search'
import { highlight, type Language } from '../src/components/highlight'
import { technologies, packages } from '../src/platform'
import { metadata } from '../src/head'
import Home from '../src/page'
import Shell from '../src/layout'
import Guide from '../src/technology/layout'
import type { Layout, Point, Scene, Space } from '../src/living/stage'

const root = new URL('../', import.meta.url)
const routes = new Set(['/', ...docs.map(doc => doc.href)])

const page = async (href: string) => (await import(new URL(`src${href}/page.tsx`, root).href)).default as Stateless
const guide = async (path: string) => {
  const Page = await page(path)
  return render(<Guide data={{ path }} params={{}} loading={false}><Page /></Guide>)
}
const ids = (html: string) => [...html.matchAll(/\sid="([^"]+)"/g)].map(match => match[1])
const links = (html: string) => [...html.matchAll(/\shref="(\/[^"]*)"/g)].map(match => match[1])
/** Retired repository URLs and pre-monorepo root paths for packages/ajo must not appear anywhere on the site. */
const retired = /github\.com\/cristianfalcone\/(?:(?:ajo-kit|ajo-js|ajo-server|ajo\.dev)\b|ajo\/blob\/main\/(?:README\.md|LLMs\.md|types\.d\.ts)\b)/

test('each technology is the first page of its own guide', () => {
  assert.equal(sections.length, technologies.length)
  for (const tech of technologies) {
    assert.equal(tech.docs, `/technology/${tech.slug}`)
    const here = locate(tech.docs)!
    assert.equal(here.section.pages[0], here.doc)
    assert.ok(here.section.pages.every(doc => doc.href === tech.docs || doc.href.startsWith(tech.docs + '/')))
    assert.equal(here.previous, undefined)
    assert.equal(locate(here.section.pages.at(-1)!.href)?.next, undefined)
    for (const name of tech.packages) {
      const item = packages.find(pkg => pkg.name === name)!
      assert.equal(locate(item.docs)?.section, here.section, name)
    }
  }
  assert.equal(locate('/docs'), undefined)
  const home = render(<Shell data={{ path: '/' }} params={{}} loading={false}><Home /></Shell>)
  assert.doesNotMatch(home, /href="\/docs(?:\/|")|>Docs</)
  for (const href of links(home)) assert.ok(routes.has(href.split('#')[0]) || href.startsWith('/llms'), href)
})

test('every documentation entry has a page, a unique route and a place in the sitemap', () => {
  assert.equal(new Set(docs.map(doc => doc.href)).size, docs.length)
  for (const doc of docs) assert.ok(existsSync(new URL(`src${doc.href}/page.tsx`, root)), doc.href)
  for (const section of sections) assert.ok(section.pages.length)
  const sitemap = readFileSync(new URL('public/sitemap.xml', root), 'utf8')
  const listed = [...sitemap.matchAll(/<loc>https:\/\/ajo\.dev([^<]*)<\/loc>/g)].map(match => match[1])
  assert.deepEqual(new Set(listed), routes)
})

test('llms.txt is the documentation registry in the llmstxt.org shape', () => {
  const lines = llms.split('\n')
  assert.equal(lines[0], '# Ajo')
  assert.match(lines[2], /^> \S/)
  assert.equal(lines.filter(line => line.startsWith('# ')).length, 1)
  assert.deepEqual(lines.filter(line => line.startsWith('## ')), sections.map(section => `## ${section.tech.name}`))
  const listed = lines.filter(line => line.startsWith('- ')).map(line => /^- \[([^\]]+)\]\(https:\/\/ajo\.dev(\/[^)]*)\): (.+)$/.exec(line)?.slice(1))
  assert.deepEqual(listed, docs.map(doc => [doc.title, doc.href, doc.description]))
  assert.doesNotMatch(llms, retired)
})

test('llms-full.txt renders every documentation page cleanly as Markdown', async () => {
  const full = await buildLlmsFull()
  assert.ok(full.startsWith(llms.trimEnd()))
  assert.doesNotMatch(full, retired)
  for (const doc of docs) {
    assert.ok(full.includes(`URL: https://ajo.dev${doc.href}`), `llms-full.txt includes ${doc.href}`)
  }
  assert.ok(full.includes('```sh\npnpm create ajo notes\n```'), 'llms-full.txt preserves fenced code blocks')
  assert.doesNotMatch(full, /data-code="/, 'llms-full.txt expands every code placeholder')
  assert.doesNotMatch(full, /Copy\n```/, 'llms-full.txt strips the Copy button label from code titles')
  assert.doesNotMatch(full, /\]\(#/, 'llms-full.txt resolves same-page fragment links to full URLs')
  assert.doesNotMatch(full, /### \[.+\]\(#/, 'llms-full.txt strips heading anchor links')

  // Verify fenced code blocks open and close cleanly, and prose outside code blocks has no literal &amp;.
  let openFence: string | null = null
  const proseLines: string[] = []
  for (const line of full.split('\n')) {
    const fence = /^(`{3,})/.exec(line)?.[1]
    if (fence) {
      if (!openFence) openFence = fence
      else if (line === openFence) openFence = null
      continue
    }
    if (!openFence) {
      assert.doesNotMatch(line, /```/, `llms-full.txt has stray backtick fence in prose: ${line}`)
      proseLines.push(line)
    }
  }
  assert.equal(openFence, null, 'llms-full.txt closes every fenced code block')
  const prose = proseLines.join('\n')
  assert.doesNotMatch(prose, /&amp;/, 'llms-full.txt has no double-escaped &amp; in prose')
  const withoutDoubleBackticks = prose.replace(/`` (?:[^`\n]|`(?!`))+ ``|``[^`\n]*`[^`\n]*``/g, '')
  assert.doesNotMatch(withoutDoubleBackticks, /(?<!`)``(?!`)/, 'llms-full.txt has no empty inline code spans')
  for (const snippet of ['`<!-- ssr:head -->`', '`db<T>()`', '`<dialog>`', '`https://<app>.apps.example.com`']) {
    assert.ok(full.includes(snippet), `llms-full.txt preserves inline code ${snippet}`)
  }
})

test('living paintings have the same layers by night and by day, publish nothing else, and their posters keep the same size', async () => {
  const { sizes, daily } = await import('../src/components/art')
  const { far, near } = await import('../src/components/seaside')
  const hero = [...far, ...near]
  const read = (name: string) => JSON.parse(readFileSync(new URL(`public/art/${name}/layout.json`, root), 'utf8'))
  const drawn = new Set<string>()
  const draws = (scene: Scene, name?: string) => scene.layers.forEach(layer => drawn.add(`${layer.asset ?? name}/${layer.image}`))
  for (const scene of (await import('../src/living/scenes/hero')).default) draws(scene)
  for (const name of ['ajo', 'kit', 'engine', 'server']) draws((await import(`../src/living/scenes/${name}.ts`)).default, name)
  for (const name of ['ajo', 'kit', 'engine', 'server', ...hero, 'hero-gull']) {
    // a scene draws every published layer; the ground, the painting's remainder, is always cut
    for (const layer of Object.keys(read(name).layers)) assert.ok(layer === 'ground' || drawn.has(`${name}/${layer}`), `no scene draws ${name}/${layer}`)
    const versions = name === 'hero-gull' ? [name] : [name, `${name}-day`]
    for (const version of versions) {
      const layout = read(version)
      if (name !== 'hero-gull') assert.deepEqual(sizes[name], layout.size, version)
      assert.deepEqual(Object.keys(layout.layers).sort(), Object.keys(read(name).layers).sort(), `${version} has the night's layers`)
      for (const layer of Object.keys(layout.layers)) assert.ok(existsSync(new URL(`public/art/${version}/${layer}.webp`, root)), `${version}/${layer}`)
      const listed = ['layout.json', ...Object.keys(layout.layers).flatMap(layer => [`${layer}.webp`, `${layer}-field.webp`])]
      for (const file of readdirSync(new URL(`public/art/${version}/`, root))) assert.ok(listed.includes(file), `${version}/${file} is not in its layout`)
    }
  }
  for (const name of daily) assert.ok(existsSync(new URL(`public/art/${name}-day.webp`, root)), `${name} has a day poster`)
  for (const name of ['hero-moon', 'hero-sun']) assert.ok(existsSync(new URL(`public/art/${name}.webp`, root)), name)
})

test('each layer of a chapter painting shades only where its paint can go', async () => {
  const { extent, place } = await import('../src/living/stage')
  const read = (name: string): Layout => JSON.parse(readFileSync(new URL(`public/art/${name}/layout.json`, root), 'utf8'))
  const turn = ([x, y]: Point, [px, py]: Point, angle: number): Point =>
    [px + Math.cos(angle) * (x - px) - Math.sin(angle) * (y - py), py + Math.sin(angle) * (x - px) + Math.cos(angle) * (y - py)]
  const clip = (value: number, limit: number) => Math.min(limit, Math.max(0, value))
  for (const name of ['ajo', 'kit', 'engine', 'server']) {
    const scene: Scene = (await import(`../src/living/scenes/${name}.ts`)).default
    const night = read(name), day = read(`${name}-day`), [width, height] = night.size
    // a single painting is drawn in its own art pixels
    const space: Space = { size: night.size, at: (_, point) => point, scale: () => 1, rect: (_, rect) => rect, layout: () => night }
    let shaded = 0, frames = 0
    for (let time = 0; time < scene.period; time += 0.25, frames++) {
      for (const layer of scene.layers) {
        const rects = [night.layers[layer.image], day.layers[layer.image]]
        const [left, top, right, bottom] = extent(layer, name, rects, time, 1, space)
        // the painted corners, swung, pulled by their string and posed, as the shader moves them
        const pose = layer.pose?.(time, 1, space), [fx, fy] = layer.follow?.(time, 1, space) ?? [0, 0]
        for (const [x, y, w, h] of rects) {
          for (const corner of [[x, y], [x + w, y], [x, y + h], [x + w, y + h]] as Point[]) {
            const [sx, sy] = layer.swing ? turn(corner, layer.swing.pivot, layer.swing.angle(time, 1, space)) : corner
            const [cx, cy] = pose ? place(pose, [sx + fx, sy + fy]) : [sx + fx, sy + fy]
            assert.ok(cx >= left && cx <= right && cy >= top && cy <= bottom, `${name} ${layer.image} leaves its bounds at ${time} s`)
          }
        }
        shaded += (clip(right, width) - clip(left, width)) * (clip(bottom, height) - clip(top, height))
      }
    }
    // each layer used to shade the whole canvas
    const canvases = shaded / frames / (width * height)
    assert.ok(canvases < 1.5, `${name} shades ${canvases.toFixed(2)} canvases a frame for ${scene.layers.length} layers`)
  }
})

test('pagination follows the reading order of the current guide', () => {
  for (const { pages } of sections) {
    for (const [index, doc] of pages.entries()) {
      const here = locate(doc.href + '/')!
      assert.equal(here.doc, doc)
      assert.equal(here.previous, pages[index - 1])
      assert.equal(here.next, pages[index + 1])
    }
  }
  assert.equal(locate('/nowhere'), undefined)
})

test('Kit hands the starter to Server for the first deploy and preserves the golden path', async () => {
  const here = locate('/technology/server/start')!
  assert.equal(here.section.tech.name, 'Ajo Server')
  assert.equal(here.previous?.href, '/technology/server')
  assert.ok(links(await guide('/technology/kit/start')).includes(here.doc.href))
  const html = render(<>{(await page(here.doc.href))({})}</>)
  assert.ok(links(html).includes('/technology/kit/start'))
  const entities: Record<string, string> = { quot: '"', lt: '<', gt: '>', amp: '&' }
  const text = (code: string) => code.replace(/<[^>]+>/g, '').replace(/&(#\d+|\w+);/g, (entity, name) => name[0] === '#' ? String.fromCharCode(+name.slice(1)) : entities[name] ?? entity)
  // the golden-path replay runs exactly these blocks, section by section, so a change here is a change to the test
  const blocks = Object.fromEntries(html.split(/(?=<h2 id=")/).slice(1).map(part => [
    /^<h2 id="([^"]+)"/.exec(part)![1],
    [...part.matchAll(/<pre[^>]*data-lang="sh"[^>]*><code>([\s\S]*?)<\/code><\/pre>/g)].map(match => text(match[1])),
  ]))
  assert.deepEqual(blocks, {
    requirements: [],
    create: ['pnpm create ajo notes\ncd notes'],
    local: [
      "echo 'net.ipv4.ip_unprivileged_port_start=80' | sudo tee /etc/sysctl.d/ajo.conf\nsudo sysctl -p /etc/sysctl.d/ajo.conf",
      'pnpm kit host create --provider local --name notes.localhost',
    ],
    digitalocean: ['doctl auth init', 'pnpm kit host create --provider digitalocean --name apps.example.com'],
    deploy: ['pnpm kit deploy'],
    admin: [],
    mail: [],
  })
  // the platforms each path needs, and what a local host leaves untested
  const words = text(html).replace(/\s+/g, ' ')
  for (const fact of ['Linux x64', 'platform_unsupported', 'WSL has not been verified', 'Linux x86_64 with KVM', 'local_unsupported', 'does not exercise outbound mail or off-host backups', 'MAIL_TOKEN']) {
    assert.ok(words.includes(fact), `the page states “${fact}”`)
  }
})

test('documentation pages render on the server with unique ids and working internal links', async () => {
  const rendered = new Map<string, string>()
  for (const doc of docs) rendered.set(doc.href, render(<>{(await page(doc.href))({})}</>))
  for (const [href, html] of rendered) {
    const prose = html.replace(/<pre[\s\S]*?<\/pre>/g, '')
    const glued = prose.match(/[\w.,;:)]<(code|a|strong|em)[ >]|<\/(code|a|strong|em)>[A-Za-z(]|<code> /)
    assert.equal(glued, null, `${href} drops a space around an inline tag near “${glued && prose.slice(Math.max(0, glued.index! - 30), glued.index! + 30)}”`)
    const words = prose.replace(/<code[\s\S]*?<\/code>/g, '').replace(/<[^>]+>/g, ' ')
    assert.doesNotMatch(words, /[—–→↗]| - /, `${href} uses a dash or arrow as punctuation`)
    assert.doesNotMatch(html, retired, `${href} links to a retired repository or pre-monorepo path`)
    const sources = [...(/<p class="source">([\s\S]*?)<\/p>/.exec(html)?.[1] ?? '').matchAll(/<a href="([^"]+)">([^<]*)<\/a>/g)]
    for (const [, link, label] of sources) {
      const [, name] = /^https:\/\/www\.npmjs\.com\/package\/([a-z-]+)$/.exec(link) ?? []
      if (name) {
        assert.equal(label, `${name} on npm`, `${href} labels ${link} by what it links`)
        continue
      }
      const [, repo, path] = /^https:\/\/github\.com\/cristianfalcone\/([^/]+)\/blob\/main\/(.+)$/.exec(link) ?? []
      assert.equal(label, `${repo} ${path}`, `${href} labels ${link} by what it links`)
      assert.ok(!path.startsWith('ai/'), `${href} links to the untracked ${link}`)
    }
    const found = ids(html)
    assert.equal(new Set(found).size, found.length, `duplicate id on ${href}`)
    assert.ok(/<h2 id="/.test(html), `${href} has sections`)
    for (const link of links(html)) {
      const [path, fragment] = link.split('#')
      if (path.startsWith('/api/') || path.startsWith('/art/') || path === '/llms.txt' || path === '/llms-full.txt') continue
      assert.ok(routes.has(path || href), `${href} links to missing ${link}`)
      if (fragment) {
        const target = rendered.get(path || href)
        if (target) assert.ok(ids(target).includes(fragment), `${href} links to missing #${fragment} on ${path || href}`)
      }
    }
  }
})

test('each documented fact is written on one owner page, and commands have one spelling', async () => {
  const owners: [RegExp, string | string[]][] = [
    [/--save-optional --save-exact ajo-engine@/, '/technology/engine/run'],
    [/100 KiB/, '/technology/kit/actions'],
    [/Authentication required/, '/technology/kit/loaders'],
    [/The request target/, '/technology/kit/loaders'],
    [/migrate status/, '/technology/kit/database'],
    [/Kit refuses any other value on the engine/, '/technology/kit/build'],
    [/ajo\.origins\/v1/, '/technology/server/host'],
    [/quickjs-ng-\d/, '/technology/engine/artifact'],
    [/Source text is stripped/, '/technology/engine/artifact'],
    [/Origin: null/, '/technology/kit/packages/auth'],
    [/FROM scratch/, '/technology/server/deploy'],
    // the golden path starts from the same command
    [/pnpm create ajo notes/, ['/technology/kit/start', '/technology/server/start']],
    [/ip_unprivileged_port_start/, '/technology/server/start'],
    [/doctl auth init/, '/technology/server/start'],
    [/On an element\s*On a stateful component/, '/technology/ajo/api'],
    [/re-entrant/, '/technology/ajo/lifecycle'],
  ]
  const entities: Record<string, string> = { quot: '"', lt: '<', gt: '>', amp: '&' }
  const text = new Map<string, string>()
  for (const doc of docs) {
    const html = render(<>{(await page(doc.href))({})}</>)
    text.set(doc.href, html.replace(/<[^>]+>/g, '').replace(/&(#\d+|\w+);/g, (entity, name) => name[0] === '#' ? String.fromCharCode(+name.slice(1)) : entities[name] ?? entity))
  }
  for (const [fact, owner] of owners) {
    assert.deepEqual([...text].filter(([, words]) => fact.test(words)).map(([href]) => href), [owner].flat(), `${fact} is written once, on ${owner}`)
  }
  for (const [href, words] of text) {
    assert.doesNotMatch(words, /\bnpm install\b|\bnpx\b|\bpnpm exec kit\b/, `${href} spells commands with pnpm and pnpm kit`)
    // kit deploy takes its host and App from package.json, and kit build seals with the installed compiler
    assert.doesNotMatch(words, /kit deploy (https?:|\S+@)|--token\b|--key\b|--compiler\b/, `${href} spells a removed kit option`)
    assert.ok((words.match(/FROM scratch/g) ?? []).length <= 1, `${href} shows one Containerfile`)
  }
})

test('guides leave the reference tables to the public README they link', async () => {
  const guides: Record<string, string> = {
    '/technology/kit/packages/auth': 'ajo packages/ajo-kit-auth/README.md',
    '/technology/kit/packages/mail': 'ajo packages/ajo-kit-mail/README.md',
    '/technology/ajo/packages/cloves': 'ajo packages/ajo-cloves/README.md',
    '/technology/ajo/packages/ui': 'ajo packages/ajo-ui/README.md',
    '/technology/ajo/packages/playa': 'ajo packages/ajo-ui-playa/README.md',
    '/technology/ajo/api': 'ajo packages/ajo/README.md#api-reference',
    '/technology/server/deploy': 'ajo-kit-server on npm',
  }
  // facts no public README owns yet stay on the guide until its README absorbs them
  const kept: Record<string, string[]> = {
    '/technology/kit/packages/mail': ['500 for the configuration refusals', '422 for every other refusal', '502 for Undelivered', '[mail] refused: code', 'replyTo', '(10,000 by default)', '3 to 254 characters', 'at most 128 bytes', 'up to 31 lowercase letters', 'up to 128 characters'],
    '/technology/ajo/packages/ui': ['Checkbox also renders indeterminate', 'Input OTP complete or incomplete', 'Progress loading, complete or indeterminate', 'selected or unselected', 'expanded or collapsed'],
    '/technology/kit/packages/auth': ['attestationObject and optional transports', 'authenticatorData, signature and userHandle', 'empty allowCredentials', 'passkey.Malformed', 'carries the session cookie twice', 'revokes the team', 'req.session holds the stored (hashed) session id'],
    '/technology/server/deploy': ['expires after 90 days', 'privileged host mounts', 'the names admin and host', 'share one deployment lock', '--resume works only with a token'],
  }
  for (const [href, reference] of Object.entries(guides)) {
    const html = render(<>{(await page(href))({})}</>)
    const words = html.replace(/<pre[\s\S]*?<\/pre>/g, '').replace(/<[^>]+>/g, '').replace(/\s+/g, ' ')
    for (const fact of kept[href] ?? []) assert.ok(words.includes(fact), `${href} keeps “${fact}”`)
    const tables = [...html.matchAll(/<thead><tr>([\s\S]*?)<\/tr><\/thead>/g)].map(match => match[1].replace(/<[^>]+>/g, ' ').replace(/\s+/g, ' ').trim())
    // the special attributes on elements and on components are written only on the site
    assert.deepEqual(tables, href === '/technology/ajo/api' ? ['Attribute Type On an element On a stateful component'] : [], `${href} restates its README`)
    assert.match(html, new RegExp(`<p class="source">Full reference: <a href="[^"]+">${reference}</a>`), `${href} links its full reference`)
  }
})

test('the home and technology pages render labeled posters without separate animation controls', async () => {
  const landing = render(<Home />)
  for (const tech of technologies) {
    const page = await guide(tech.docs)
    for (const html of [landing, page]) {
      assert.ok(html.includes(`aria-label="${tech.alt}"`), tech.name)
      assert.equal(html.includes('type="range"'), false, tech.name)
      assert.ok(html.includes(`src="/art/${tech.slug}.webp"`))
      assert.ok(html.includes(`src="/art/${tech.slug}-day.webp"`))
    }
  }
  assert.equal(landing.match(/class="living" role="img"/g)?.length, 5)
  assert.ok(landing.includes('href="/technology/kit/start"'))
  assert.ok(landing.includes('pnpm create ajo notes'))
})

test('the landing and technologies render before JavaScript', async () => {
  const landing = render(<Home />)
  assert.doesNotMatch(landing.replace(/<pre[\s\S]*?<\/pre>/g, '').replace(/<[^>]+>/g, ' '), /[—–→↗]/)
  assert.match(landing, /Small pieces,/)
  assert.match(landing, /lanterns lit/)
  const forms = readFileSync(new URL('src/page.tsx', root), 'utf8').match(/<form method="post"[^>]*>/g) ?? []
  assert.ok(forms.length)
  for (const form of forms) assert.match(form, /\saction="\?\/\w+"/, 'a landing example form posts to its action without JavaScript')
  for (const tech of technologies) assert.ok(landing.includes(`id="${tech.slug}"`), tech.slug)
  for (const item of packages) assert.ok(landing.includes(item.name), item.name)
  assert.doesNotMatch(render(<Shell data={{ path: '/' }} params={{}} loading={false}><Home /></Shell>), retired, 'the site shell links to a retired repository or pre-monorepo path')
  for (const tech of technologies) {
    const html = await guide(tech.docs)
    assert.ok(html.includes(`>${tech.name}</h1>`), tech.slug)
    assert.doesNotMatch(html, retired, `${tech.slug} links to a retired repository or pre-monorepo path`)
    for (const [, , href] of tech.features) {
      const [path, fragment] = href.split('#')
      assert.ok(routes.has(path), href)
      if (fragment) assert.ok(ids(await guide(path)).includes(fragment), href)
    }
  }
})

test('versions, statuses and chapter facts come from the platform registry', async () => {
  const landing = render(<Home />)
  for (const tech of technologies) {
    assert.doesNotMatch(tech.status, /\d+\.\d+\.\d+/, `${tech.slug} status names no release`)
    const main = packages.find(item => item.name === tech.packages[0])!
    const html = await guide(tech.docs)
    assert.ok(html.includes(`${tech.name} <span>v${main.version}</span>`), tech.slug)
    assert.ok(html.includes(`<p class="guide-status">${tech.status}</p>`), tech.slug)
    assert.ok(landing.includes(`<a href="${main.docs}">${main.name}</a>`))
    assert.deepEqual(links(html.match(/<nav class="docs-nav"[\s\S]*?<\/nav>/)![0]), locate(tech.docs)!.section.pages.map(doc => doc.href))
    for (const [term, text, href] of tech.features) assert.ok(landing.includes(`<dt><a href="${href}">${term}</a></dt><dd>${text}</dd>`), term)
  }
  assert.ok(landing.includes('Deploy from a named branch'), 'the server chapter shows the server example')
  const ajo = packages.find(item => item.name === 'ajo')!, version = ajo.version
  ajo.version = '9.9.9'
  try { assert.ok(render(<Home />).includes('browser runtime, ajo 9.9.9,'), 'the landing names the registry version') }
  finally { ajo.version = version }
})

test('code is highlighted without losing or reordering a character', () => {
  const samples: [Language, string][] = [
    ['tsx', `const A: Stateful<{ n: number }> = function* () {\n  let x = 1 // note\n  for (const { n } of this) yield <b class="k" set:onclick={() => this.next(() => x += n)}>{x} {'<'}</b>\n}`],
    ['ts', 'export async function page(req: Request) { return { n: 1.5, s: `a${1}b` } }'],
    ['sh', 'NODE_ENV=production pnpm exec kit build --compiler ./x # seal\ncd app && pnpm dev'],
    ['json', '{ "type": "module", "n": 3, "ok": true, "list": [null] }'],
    ['html', '<!DOCTYPE html>\n<div id="root"><!-- ssr:root --></div>'],
  ]
  for (const [lang, code] of samples) {
    const tokens = highlight(code, lang)
    assert.equal(tokens.map(([, text]) => text).join(''), code, lang)
  }
  const tsx = highlight(samples[0][1], 'tsx')
  assert.ok(tsx.some(([kind, text]) => kind === 'tok-k' && text === 'function'))
  assert.ok(tsx.some(([kind, text]) => kind === 'tok-c' && text === '// note'))
  assert.ok(tsx.some(([kind, text]) => kind === 'tok-a' && text === 'set:onclick'))
  assert.ok(!tsx.some(([kind, text]) => kind === 'tok-g' && text === '<{'), 'generics are not tags')
})

test('search needs every word and prefers headings', () => {
  const entries = [
    { href: '/a', page: 'Routing', section: 'Ajo Kit', text: 'Pages and layouts follow files.' },
    { href: '/b#layouts', page: 'Project setup', section: 'Ajo Kit', heading: 'Layouts', text: 'A layout wraps pages.' },
    { href: '/c', page: 'Mail', section: 'Packages', text: 'Deliver messages.' },
  ]
  assert.deepEqual(rank(entries, '   '), [])
  const engine = { href: '/technology/engine', page: 'Overview', section: 'Ajo Engine', text: 'Run a compiled app.' }
  assert.equal(rank([entries[0], engine, { ...entries[1], heading: 'Engine config' }], 'engine')[0], engine)
  assert.equal(rank(entries, 'kit layouts')[0].href, '/b#layouts')
  assert.equal(rank(entries, 'LAYOUTS')[0].href, '/b#layouts')
  assert.deepEqual(rank(entries, 'layouts files').map(entry => entry.href), ['/a'])
  assert.deepEqual(rank(entries, 'layouts nowhere-at-all'), [])
  assert.equal(excerpt('alpha beta gamma delta', 'alpha', 12), 'alpha beta…')
  const long = `${'word '.repeat(30)}needle and the rest`
  assert.ok(excerpt(long, 'needle').startsWith('…') && excerpt(long, 'needle').includes('needle and the rest'))
})

test('metadata has one canonical URL without a trailing slash', () => {
  const head = metadata('Routing · Ajo Kit', 'Pages and layouts.', '/technology/kit/routing/')
  assert.deepEqual(head.link, [{ rel: 'canonical', href: 'https://ajo.dev/technology/kit/routing' }])
  assert.deepEqual(metadata('Ajo', 'x', '/').link, [{ rel: 'canonical', href: 'https://ajo.dev/' }])
  assert.ok(head.meta?.some(item => 'name' in item && item.name === 'description' && item.content === 'Pages and layouts.'))
})
