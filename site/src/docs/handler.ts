import type { Component } from 'ajo'
import { render } from 'ajo/html'
import { jsx } from 'ajo/jsx-runtime'
import type { Head, Request, Response } from 'ajo-kit'
import { send } from 'ajo-kit/server'
import { docs, locate, type Entry } from './nav'
import { metadata } from '../head'

export const layout = (req: Request) => ({ path: req.path })

const layers = new Set(['Ajo', 'Ajo Kit', 'Ajo Engine', 'Ajo Server'])

export const head = (req: Request): Head => {
  const here = locate(req.path)
  if (!here) return {}
  const label = layers.has(here.section.title) ? here.section.title : 'Ajo'
  return metadata(`${here.doc.title} · ${label} docs`, here.doc.description, here.doc.href)
}

const pages = import.meta.glob<Component>('/src/docs/**/page.tsx', { eager: true, import: 'default' })

const decode = (html: string) => html
  .replace(/<[^>]+>/g, ' ')
  .replace(/&#(\d+);/g, (_, code) => String.fromCharCode(Number(code)))
  .replace(/&(amp|lt|gt|quot|nbsp);/g, (_, name) => ({ amp: '&', lt: '<', gt: '>', quot: '"', nbsp: ' ' })[name as 'amp'])
  .replace(/\s+/g, ' ')
  .trim()

/** Splits each rendered page at its h2/h3 headings. */
function build(): Entry[] {
  const entries: Entry[] = []
  for (const doc of docs) {
    const page = pages[`/src${doc.href}/page.tsx`]
    if (!page) continue
    const section = locate(doc.href)!.section.title
    const html = render(jsx(page, {}))
    const parts = html.split(/(?=<h[23][^>]*\sid=")/)
    entries.push({ href: doc.href, page: doc.title, section, text: `${doc.description} ${decode(parts[0])}`.slice(0, 700) })
    for (const part of parts.slice(1)) {
      const match = /^<h[23][^>]*\sid="([^"]+)"[^>]*>([\s\S]*?)<\/h[23]>/.exec(part)
      if (!match) continue
      entries.push({ href: `${doc.href}#${match[1]}`, page: doc.title, section, heading: decode(match[2]), text: decode(part.slice(match[0].length)).slice(0, 700) })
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
