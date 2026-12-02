import type { Stateless } from 'ajo'
import { render } from 'ajo/html'
import { jsx } from 'ajo/jsx-runtime'
import { origin } from '../head.ts'
import { llms } from './llms.ts'
import { sections } from './nav.ts'

const entities: Record<string, string> = { quot: '"', lt: '<', gt: '>', amp: '&', nbsp: ' ' }
const genericCodeLabels = new Set(['Terminal', 'Text', 'TSX', 'TypeScript', 'JSON', 'HTML', 'CSS', 'JavaScript'])

const unescape = (value: string) => value.replace(
  /&(#\d+|#x[\da-fA-F]+|\w+);/g,
  (entity, name: string) => name[0] === '#'
    ? String.fromCharCode(name[1] === 'x' ? parseInt(name.slice(2), 16) : Number(name.slice(1)))
    : entities[name] ?? entity,
)

const inlineCode = (text: string) => {
  const longest = Math.max(0, ...[...text.matchAll(/`+/g)].map(match => match[0].length))
  const fence = '`'.repeat(longest + 1)
  const pad = text.startsWith('`') || text.endsWith('`') ? ' ' : ''
  return `${fence}${pad}${text}${pad}${fence}`
}

const inline = (html: string, pageHref: string): string => {
  const spans: string[] = []
  const text = unescape(
    html
      .replace(/<code[^>]*>([\s\S]*?)<\/code>/g, (_, inner: string) => {
        const index = spans.push(inlineCode(unescape(inner.replace(/<[^>]+>/g, '')))) - 1
        return `\u0000${index}\u0000`
      })
      .replace(/<a[^>]*href="([^"]+)"[^>]*>([\s\S]*?)<\/a>/g, (_, href: string, label: string) => {
        const url = href.startsWith('#') ? `${origin}${pageHref}${href}` : href.startsWith('/') ? `${origin}${href}` : href
        return `[${label.replace(/<[^>]+>/g, '').trim()}](${url})`
      })
      .replace(/<strong[^>]*>([\s\S]*?)<\/strong>/g, (_, inner: string) => `**${inner.replace(/<[^>]+>/g, '')}**`)
      .replace(/<em[^>]*>([\s\S]*?)<\/em>/g, (_, inner: string) => `*${inner.replace(/<[^>]+>/g, '')}*`)
      .replace(/<[^>]+>/g, '')
      .replace(/\s+/g, ' ')
      .trim(),
  )
  return text.replace(/\u0000(\d+)\u0000/g, (_, index: string) => spans[Number(index)])
}

/** Turns one rendered documentation page into clean Markdown for AI agents. */
export function htmlToMarkdown(html: string, pageHref = '/docs'): string {
  const blocks: string[] = []
  const cleaned = html
    .replace(/<figure class="doc-figure">[\s\S]*?<\/figure>/g, '')
    .replace(/<ul class="cards">[\s\S]*?<\/ul>/g, '')

  // Extract fenced code blocks first so their contents are never touched by prose rules.
  const codes: string[] = []
  const withPlaceholders = cleaned.replace(
    /<figure class="code">[\s\S]*?<pre[^>]*data-lang="([^"]*)"[^>]*><code>([\s\S]*?)<\/code><\/pre>[\s\S]*?<\/figure>|<pre[^>]*data-lang="([^"]*)"[^>]*><code>([\s\S]*?)<\/code><\/pre>/g,
    (match, lang1: string | undefined, body1: string | undefined, lang2: string | undefined, body2: string | undefined) => {
      const lang = lang1 ?? lang2 ?? ''
      const body = unescape((body1 ?? body2 ?? '').replace(/<[^>]+>/g, '')).trimEnd()
      const titleMatch = /<span class="code-title">([\s\S]*?)<\/span>/.exec(match)
      const title = titleMatch ? inline(titleMatch[1], pageHref) : ''
      const label = title && !genericCodeLabels.has(title) ? `${title}\n` : ''
      const longest = Math.max(2, ...[...body.matchAll(/`+/g)].map(item => item[0].length))
      const fence = '`'.repeat(longest + 1)
      const index = codes.push(`${label}${fence}${lang}\n${body}\n${fence}`) - 1
      return `<p data-code="${index}"></p>`
    },
  )

  const token = /<(h2|h3)\b[^>]*>([\s\S]*?)<\/\1>|<div class="table"[^>]*>([\s\S]*?)<\/div>|<aside class="note[^"]*"[^>]*>([\s\S]*?)<\/aside>|<(ul|ol)\b[^>]*>([\s\S]*?)<\/\5>|<p\b[^>]*data-code="(\d+)"[^>]*><\/p>|<p\b[^>]*>([\s\S]*?)<\/p>/g
  let match: RegExpExecArray | null
  while ((match = token.exec(withPlaceholders)) !== null) {
    const [, heading, headingBody, tableBody, noteBody, listTag, listBody, codeIndex, paraBody] = match
    if (codeIndex !== undefined) {
      blocks.push(codes[Number(codeIndex)])
    } else if (heading) {
      const text = inline(headingBody.replace(/<a\b[^>]*class="anchor"[^>]*>([\s\S]*?)<\/a>/g, '$1'), pageHref)
      if (text) blocks.push(`${heading === 'h2' ? '###' : '####'} ${text}`)
    } else if (tableBody) {
      const heads = [...tableBody.matchAll(/<th[^>]*>([\s\S]*?)<\/th>/g)].map(item => inline(item[1], pageHref).replace(/\|/g, '\\|'))
      const rows = [...tableBody.matchAll(/<tbody[^>]*>([\s\S]*?)<\/tbody>/g)]
        .flatMap(section => [...section[1].matchAll(/<tr[^>]*>([\s\S]*?)<\/tr>/g)])
        .map(row => [...row[1].matchAll(/<td[^>]*>([\s\S]*?)<\/td>/g)].map(cell => inline(cell[1], pageHref).replace(/\|/g, '\\|')))
      if (heads.length) {
        blocks.push([
          `| ${heads.join(' | ')} |`,
          `| ${heads.map(() => '---').join(' | ')} |`,
          ...rows.map(cells => `| ${cells.join(' | ')} |`),
        ].join('\n'))
      }
    } else if (noteBody) {
      const titleMatch = /<p class="note-title">([\s\S]*?)<\/p>/.exec(noteBody)
      const title = titleMatch ? inline(titleMatch[1], pageHref) : ''
      const body = noteBody.replace(/<p class="note-title">[\s\S]*?<\/p>/, '')
      const lines = [...body.matchAll(/<(p|li)\b[^>]*>([\s\S]*?)<\/\1>/g)]
        .map(([, tag, inner]) => `${tag === 'li' ? '- ' : ''}${inline(inner, pageHref)}`)
        .filter(Boolean)
      if (lines.length) {
        if (title && lines[0].startsWith('- ')) {
          blocks.push([`> **${title}:**`, ...lines.map(line => `> ${line}`)].join('\n'))
        } else {
          const prefix = title ? `**${title}:** ` : ''
          blocks.push(lines.map((line, i) => `> ${i === 0 ? prefix : ''}${line}`).join('\n'))
        }
      }
    } else if (listTag && listBody) {
      const items = [...listBody.matchAll(/<li[^>]*>([\s\S]*?)<\/li>/g)].map((item, i) => {
        const parts = item[1]
          .split(/(<p\b[^>]*data-code="\d+"[^>]*><\/p>)/)
          .map(part => {
            const placeholder = /^<p\b[^>]*data-code="(\d+)"[^>]*><\/p>$/.exec(part)
            return placeholder ? codes[Number(placeholder[1])] : inline(part, pageHref)
          })
          .filter(Boolean)
        return `${listTag === 'ol' ? `${i + 1}.` : '-'} ${parts.join('\n\n')}`
      })
      if (items.length) blocks.push(items.join('\n'))
    } else if (paraBody) {
      const text = inline(paraBody, pageHref)
      if (text) blocks.push(text)
    }
  }

  // Drop trailing headings left empty after removing the bottom Cards list.
  while (blocks.length && /^#{3,4} /.test(blocks.at(-1)!)) blocks.pop()

  return blocks.join('\n\n')
}

const root = new URL('../../', import.meta.url)

/** Builds GET /llms-full.txt directly from the live documentation page modules. */
export async function buildLlmsFull(
  load: (href: string) => Promise<Stateless> = async href => (await import(new URL(`src${href}/page.tsx`, root).href)).default as Stateless,
): Promise<string> {
  const parts: string[] = [llms.trimEnd()]
  for (const section of sections) {
    for (const doc of section.pages) {
      const Page = await load(doc.href)
      const html = render(jsx(Page, {}))
      parts.push([
        '---',
        '',
        `## ${section.title}: ${doc.title}`,
        '',
        `URL: ${origin}${doc.href}`,
        '',
        `> ${doc.description}`,
        '',
        htmlToMarkdown(html, doc.href),
      ].join('\n'))
    }
  }
  return `${parts.join('\n\n')}\n`
}
