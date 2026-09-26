import type { Host } from 'ajo'
import { dom, media, resize, visibility } from 'ajo-cloves'
import { daylight } from '../cloves'
import type { Rect, Scene, Stage, Variant } from './stage'

/** Living paintings, loaded only when one is about to move. */
const scenes = {
  ajo: () => import('./scenes/ajo'),
  engine: () => import('./scenes/engine'),
  hero: () => import('./scenes/hero'),
  kit: () => import('./scenes/kit'),
  server: () => import('./scenes/server'),
}

export type Name = keyof typeof scenes

export const alive = (name: string): name is Name => name in scenes

type Draw = (time: number, amount: number) => void

/**
 * A living painting on a host: it loads near the screen, follows the theme,
 * and moves while `moving` holds, the page is visible and the host is on
 * screen, unless the reader prefers reduced motion. `ready` turns true once
 * WebGL has taken over from the posters; call `sync()` on every render.
 */
export const living = (host: Host, options: { canvases: () => (HTMLCanvasElement | null)[]; name: Name; moving: () => boolean }) => {

  const still = media(host, { query: () => '(prefers-reduced-motion: reduce)' })
  const page = visibility(host)
  const seen = inView(host)
  const light = daylight(host)
  const art = painting(host, { canvases: options.canvases, name: options.name, day: () => light.day })
  const time = clock(host, {
    span: () => art.span,
    active: () => art.ready && !still.matches && page.visible && seen.visible && options.moving(),
    frame: art.draw,
  })

  return {
    get ready() { return art.ready },
    get day() { return light.day },
    sync() {
      still.sync()
      if (seen.visible && !still.matches) art.load()
      art.sync()
      time.sync()
    },
  }
}

/** How long the light takes to turn from night to day, in milliseconds (as long as the sky's own turn in CSS). */
const dawn = 2200

/**
 * A painting (or a composition of paintings) drawn by WebGL into one or more
 * canvases that share a clock; `ready` turns true once the first frame matches
 * the posters. Each asset's position is read from its poster, an <img
 * data-asset> inside the host, so the page's CSS owns the composition. It
 * follows `day`, cross-fading from one version to the other when it changes.
 */
const painting = (host: Host, options: { canvases: () => (HTMLCanvasElement | null)[]; name: Name; day: () => boolean }) => {

  let stages: Stage[] = []
  let started = false
  // The fade between versions: from one mix to another, since a moment.
  let fade = { from: 0, to: 0, start: 0 }
  let last: [number, number] = [0, 0]
  let draws = 0
  let seen = -1
  let request = 0

  const progress = () => Math.min(Math.max((performance.now() - fade.start) / dawn, 0), 1)
  const mix = (t = progress()) => t < 1 ? fade.from + (fade.to - fade.from) * t * t * (3 - 2 * t) : fade.to

  // Posters exist for both versions and CSS shows one; the visible one places the asset.
  // Their boxes are read once, and again after a resize or when the light turns.
  const boxes = new Map<string, Rect | null>()
  const locate = (canvas: HTMLCanvasElement, index: number) => (asset: string): Rect | null => {
    const key = `${index} ${asset}`
    if (!boxes.has(key)) {
      const poster = [...host.querySelectorAll<HTMLImageElement>(`img[data-asset="${asset}"]`)].find(img => img.getClientRects().length)
      const [box, origin] = [poster?.getBoundingClientRect(), canvas.getBoundingClientRect()]
      boxes.set(key, box ? [box.x - origin.x, box.y - origin.y, box.width, box.height] : null)
    }
    return boxes.get(key)!
  }
  const size = resize(host, { target: () => host, onResize: () => boxes.clear() })

  // A still painting redraws itself through a fade; a moving one is redrawn by its clock anyway.
  const tick = () => {
    if (draws === seen) view.draw(...last)
    seen = draws
    request = progress() < 1 ? requestAnimationFrame(tick) : 0
  }

  if (dom(host)) {
    host.signal.addEventListener('abort', () => cancelAnimationFrame(request))
    // the posters are sized by the viewport as well as by the host
    addEventListener('resize', () => boxes.clear(), { signal: host.signal })
  }

  const view = {
    ready: false,
    span: 1,
    /** Starts loading; safe to call on every render. */
    load() {
      const canvases = options.canvases()
      if (started || !dom(host) || canvases.some(canvas => !canvas)) return
      started = true
      const { name } = options
      const variant: Variant = options.day() ? 'day' : 'night'
      fade = { from: +options.day(), to: +options.day(), start: 0 }
      Promise.all([import('./stage'), scenes[name]()])
        .then(async ([{ stage }, { default: exported }]) => {
          const list: Scene[] = [exported].flat()
          const results = await Promise.all(list.map((scene, index) =>
            stage(canvases[index]!, scene, { asset: name, locate: locate(canvases[index]!, index), variant }, host.signal)))
          if (results.some(result => !result)) return
          stages = results as Stage[]
          view.span = list[0].span ?? list[0].period
          view.draw(0, 0)
          host.next(() => view.ready = true)
        })
        .catch(error => error?.name === 'AbortError' || console.error(error))
    },
    /** Follows the theme once the painting is up; call on every render. */
    sync() {
      size.sync()
      const to = +options.day()
      if (!view.ready || to === fade.to) return
      Promise.all(stages.map(stage => stage.load(to ? 'day' : 'night'))).then(() => {
        if (+options.day() !== to || to === fade.to) return
        fade = { from: mix(), to, start: performance.now() }
        boxes.clear()
        seen = -1
        request ||= requestAnimationFrame(tick)
      }, error => error?.name === 'AbortError' || console.error(error))
    },
    draw(time: number, amount: number) {
      last = [time, amount]
      draws++
      const value = mix()
      for (const stage of stages) {
        stage.mix = value
        stage.draw(time, amount)
      }
    },
  }

  return view
}

/**
 * A clock for closed loops. The amount of motion eases toward 1 while active and
 * back to 0 after, and time runs at that same rate, so a scene has inertia: it
 * gathers pace as it wakes and slows to a stop as it settles (a flywheel coasts,
 * the wind drops) instead of jumping or rewinding. Time wraps at the span.
 */
const clock = (host: Host, options: { active: () => boolean; span: () => number; frame: Draw }) => {

  let time = 0
  let amount = 0
  let last = 0
  let request = 0

  const tick = (now: number) => {
    const step = last ? Math.min((now - last) / 1000, 0.1) : 0
    last = now
    const target = options.active() ? 1 : 0
    amount += (target - amount) * (1 - Math.exp(-step / 0.6))
    if (!target && amount < 0.002) amount = 0
    time = (time + step * amount) % options.span()
    options.frame(time, amount)
    if (amount > 0 || target) request = requestAnimationFrame(tick)
    else request = last = 0
  }

  if (dom(host)) host.signal.addEventListener('abort', () => cancelAnimationFrame(request))

  return {
    /** Starts ticking when there is something to animate; call on every render. */
    sync() {
      if (!request && dom(host) && options.active()) request = requestAnimationFrame(tick)
    },
  }
}

/** Whether the host is on (or near) the screen. */
const inView = (host: Host, options: { margin?: string } = {}) => {

  const view = { visible: false }

  if (dom(host) && typeof IntersectionObserver != 'undefined') {
    const observer = new IntersectionObserver(entries => {
      const visible = entries.at(-1)!.isIntersecting
      if (visible !== view.visible) host.next(() => view.visible = visible)
    }, { rootMargin: options.margin ?? '80px' })
    observer.observe(host)
    host.signal.addEventListener('abort', () => observer.disconnect())
  }

  return view
}
