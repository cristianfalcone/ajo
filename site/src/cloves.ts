import type { Host } from 'ajo'
import { dom, frame } from 'ajo-cloves'

/**
 * What lies under a sticky bar: whether the page has scrolled, and whether a
 * wall (a painted night section, marked `data-wall`) is behind the bar's
 * middle. Call `sync()` on every render so a new page is read at once.
 */
export const backdrop = (host: Host, options: { target: () => HTMLElement | null; wall: () => boolean }) => {

  const view = {
    scrolled: false,
    wall: options.wall(),
    sync() { if (dom(host)) read() },
  }

  const read = frame(() => {
    const bar = options.target()
    if (!bar) return
    const line = bar.getBoundingClientRect().top + bar.offsetHeight / 2
    const scrolled = scrollY > 2
    const wall = [...document.querySelectorAll('[data-wall]')].some(el => {
      const box = el.getBoundingClientRect()
      return box.top <= line && box.bottom > line
    })
    if (scrolled !== view.scrolled || wall !== view.wall) host.next(() => { view.scrolled = scrolled; view.wall = wall })
  })

  if (dom(host)) {
    addEventListener('scroll', read, { passive: true, signal: host.signal })
    addEventListener('resize', read, { signal: host.signal })
    host.signal.addEventListener('abort', () => read.cancel())
  }

  return view
}
