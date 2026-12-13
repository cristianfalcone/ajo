import type { Component } from 'ajo'
import { render } from 'ajo/html'
import { jsx } from 'ajo/jsx-runtime'
import type { Request, Response } from 'ajo-kit'
import { send } from 'ajo-kit/server'
import { sections, type Entry } from './nav'

const pages = import.meta.glob<Component>('/src/technology/**/page.tsx', { eager: true, import: 'default' })

const decode = (html: string) => html
  .replace(/<figure class="experiment"[\s\S]*?<\/figure>/g, '')
  .replace(/<button\b[\s\S]*?<\/button>/g, '')
  .replace(/<\/?(a|code|strong|em|span)\b[^>]*>/g, '')
  .replace(/<[^>]+>/g, ' ')
  .replace(/&#(\d+);/g, (_, code) => String.fromCharCode(Number(code)))
  .replace(/&(amp|lt|gt|quot|nbsp);/g, (_, name) => ({ amp: '&', lt: '<', gt: '>', quot: '"', nbsp: ' ' })[name as 'amp'])
  .replace(/\s+/g, ' ')
  .trim()

/** Splits each rendered page at its h2/h3 headings. */
function build(): Entry[] {
  const entries: Entry[] = []
  for (const { tech, pages: list } of sections) for (const doc of list) {
    const section = tech.name
    const html = render(jsx(pages[`/src${doc.href}/page.tsx`], {}))
    const headings = [...html.matchAll(/<h[23][^>]*\sid="([^"]+)"[^>]*>([\s\S]*?)<\/h[23]>/g)]
    const intro = decode(html.slice(0, headings[0]?.index))
    entries.push({ href: doc.href, page: doc.title, section, text: `${doc.description} ${intro}`.trimEnd().slice(0, 700) })
    for (const [index, match] of headings.entries()) {
      const body = html.slice(match.index + match[0].length, headings[index + 1]?.index)
      entries.push({
        href: `${doc.href}#${match[1]}`, page: doc.title, section, heading: decode(match[2]),
        example: body.includes('<figure class="experiment"') || undefined,
        text: decode(body).slice(0, 700),
      })
    }
  }
  return entries
}

let index: Entry[] | undefined

/** GET /api/docs: the search index, built once from the same pages readers see. */
export default {
  get(_req: Request, res: Response) {
    if (import.meta.env.DEV) return send(res, 200, build())
    send(res, 200, index ??= build(), { 'Cache-Control': 'public, max-age=300' })
  },
}
