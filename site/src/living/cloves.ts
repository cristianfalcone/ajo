import type { Host } from 'ajo'
import { dom } from 'ajo-cloves'
import type { Rect, Scene } from './stage'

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
 * A painting (or a composition of paintings) drawn by WebGL into one or more
 * canvases that share a clock; `ready` turns true once the first frame matches
 * the posters. Each asset's position is read from its poster, an <img
 * data-asset> inside the host, so the page's CSS owns the composition.
 */
export const painting = (host: Host, options: { canvases: () => (HTMLCanvasElement | null)[]; name: () => Name }) => {

  let draws: Draw[] = []
  let started = false

  const locate = (canvas: HTMLCanvasElement) => (asset: string): Rect | null => {
    const poster = host.querySelector<HTMLImageElement>(`img[data-asset="${asset}"]`)
    if (!poster) return null
    const [box, origin] = [poster.getBoundingClientRect(), canvas.getBoundingClientRect()]
    return [box.x - origin.x, box.y - origin.y, box.width, box.height]
  }

  const view = {
    ready: false,
    span: 1,
    /** Starts loading; safe to call on every render. */
    load() {
      const canvases = options.canvases()
      if (started || !dom(host) || canvases.some(canvas => !canvas)) return
      started = true
      const name = options.name()
      Promise.all([import('./stage'), scenes[name]()])
        .then(async ([{ stage }, { default: exported }]) => {
          const list: Scene[] = [exported].flat()
          const results = await Promise.all(list.map((scene, index) =>
            stage(canvases[index]!, scene, { asset: name, locate: locate(canvases[index]!) }, host.signal)))
          if (results.some(result => !result)) return
          draws = results as Draw[]
          view.span = list[0].span ?? list[0].period
          view.draw(0, 0)
          host.next(() => view.ready = true)
        })
        .catch(error => error?.name === 'AbortError' || console.error(error))
    },
    draw(time: number, amount: number) {
      for (const draw of draws) draw(time, amount)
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
export const clock = (host: Host, options: { active: () => boolean; span: () => number; frame: Draw }) => {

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
export const inView = (host: Host, options: { margin?: string } = {}) => {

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
