import type { Stateful } from 'ajo'
import { dom, frame } from 'ajo-cloves'

type Heading = { id: string; text: string; level: number }

/**
 * "On this page": read from the rendered article after each navigation, with
 * the heading nearest the top of the viewport marked as current.
 */
const Contents: Stateful<{ path: string }, 'nav'> = function* () {

  let headings: Heading[] = []
  let current = ''
  let seen: string | undefined
  let elements: HTMLElement[] = []

  const browser = dom(this)

  const spy = frame(() => {
    let id = elements[0]?.id ?? ''
    const edge = parseFloat(getComputedStyle(document.documentElement).scrollPaddingTop) + 32
    for (const element of elements) {
      if (element.getBoundingClientRect().top > edge) break
      id = element.id
    }
    if (id !== current) this.next(() => current = id)
  })

  const scan = () => {
    elements = [...document.querySelectorAll<HTMLElement>('.prose h2[id], .prose h3[id]')]
    this.next(() => headings = elements.map(element => ({
      id: element.id,
      text: element.textContent ?? '',
      level: element.localName === 'h3' ? 3 : 2,
    })))
    spy()
  }

  if (browser) {
    addEventListener('scroll', spy, { passive: true, signal: this.signal })
    this.signal.addEventListener('abort', () => spy.cancel())
  }

  for (const { path } of this) {
    if (browser && path !== seen) {
      seen = path
      queueMicrotask(scan)
    }
    yield headings.length > 0 && (
      <>
        <p class="docs-contents-title">On this page</p>
        <ul>
          {headings.map(heading => (
            <li key={heading.id} data-level={heading.level}>
              <a href={`#${heading.id}`} aria-current={heading.id === current ? 'location' : undefined}>{heading.text}</a>
            </li>
          ))}
        </ul>
      </>
    )
  }
}

Contents.is = 'nav'
Contents.attrs = { 'aria-label': 'On this page' }

export default Contents
