import type { Host } from 'ajo'
import { dom, media, resize, visibility } from 'ajo-cloves'
import { daylight } from '../cloves'
import type { Diagram, Sheet } from './diagram'
import type { Rect, Scene, Stage, Variant } from './stage'

/** Each study loads its own paint and geometry when it approaches the viewport. */
const scenes = {
  ajo: () => import('./scenes/ajo'),
  engine: () => import('./scenes/engine'),
  hero: () => import('./scenes/hero'),
  kit: () => import('./scenes/kit'),
  server: () => import('./scenes/server'),
}

export type Name = Exclude<keyof typeof scenes, 'hero'>

type Options = {
  canvases: () => (HTMLCanvasElement | null)[]
  name: keyof typeof scenes
  moving: () => boolean
  diagram?: () => Sheet | null
}

/** The painting and its geometry share one clock. */
export const living = (host: Host, options: Options) => {
  const still = media(host, { query: () => '(prefers-reduced-motion: reduce)' })
  const page = visibility(host)
  const seen = inView(host)
  const light = daylight(host)
  // Read media queries on host updates. Polling matches in an animation frame can
  // consume a preference change before the browser delivers its change event.
  let reduced = still.matches
  let day = light.day
  const art = painting(host, { ...options, day: () => day, redraw: schedule })
  let time = 0
  let amount = 0
  let orbit = 0
  let last = 0
  let request = 0

  function schedule() {
    if (!request && seen.visible && page.visible && !host.signal.aborted) request = requestAnimationFrame(tick)
  }

  const tick = (now: number) => {
    request = 0
    if (!page.visible || !seen.visible) { last = 0; return }
    const step = last ? Math.min((now - last) / 1000, 0.1) : 0
    const sheet = options.diagram?.()
    if (reduced) time = amount = orbit = 0
    if (art.ready && !reduced) {
      // The flywheel coasts as the wind drops.
      const target = options.moving() ? 1 : 0
      if (sheet) orbit += (sheet.pointer - orbit) * (1 - Math.exp(-step / 0.18))
      amount += (target - amount) * (1 - Math.exp(-step / 0.6))
      if (!target && amount < 0.002) amount = 0
      time = (time + step * amount) % art.span
      if (amount || target) schedule()
    }
    last = request ? now : 0
    if (!reduced && art.ready && sheet?.cut !== 1) art.draw(time, amount)
    if (art.diagram && sheet?.cut) art.diagram({ ...sheet, pointer: orbit }, time, amount, day)
  }

  if (dom(host)) host.signal.addEventListener('abort', () => cancelAnimationFrame(request))

  return {
    get ready() { return art.ready && !reduced },
    get day() { return day },
    get model() { return !!art.diagram },
    get still() { return reduced },
    sync() {
      reduced = still.matches
      day = light.day
      if (seen.visible) art.load(!reduced)
      art.sync()
      schedule()
    },
  }
}

const dawn = 2200

/** Resolve the geometry even without WebGL. Only animated paintings need textures. */
const painting = (host: Host, options: Options & { day: () => boolean; redraw: () => void }) => {
  let stages: Stage[] = []
  let loading: Promise<Scene[]> | undefined
  let started = false
  let fade = { from: 0, to: 0, start: 0 }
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
  const resizeScene = () => { boxes.clear(); options.redraw() }
  const size = resize(host, { target: () => host, onResize: resizeScene })
  if (dom(host)) addEventListener('resize', resizeScene, { signal: host.signal })

  const report = (error: Error) => { if (error.name !== 'AbortError') console.error(error) }
  const view = {
    ready: false,
    span: 1,
    diagram: undefined as Diagram | undefined,
    load(animate: boolean) {
      if (!dom(host) || started || (!animate && !options.diagram)) return
      const { name } = options
      if (!loading) {
        loading = scenes[name]().then(scene => {
          if (!host.signal.aborted && 'diagram' in scene && options.diagram?.()?.canvas.getContext('2d')) {
            host.next(() => view.diagram = scene.diagram)
          }
          return [scene.default].flat()
        })
        if (!animate) loading.catch(report)
      }
      if (!animate) return
      const canvases = options.canvases()
      if (canvases.some(canvas => !canvas)) return
      started = true
      const variant: Variant = options.day() ? 'day' : 'night'
      fade = { from: +options.day(), to: +options.day(), start: 0 }
      Promise.all([import('./stage'), loading])
        .then(async ([{ stage }, list]) => {
          if (host.signal.aborted) return
          const results = await Promise.all(list.map((scene, index) =>
            stage(canvases[index]!, scene, { asset: name, locate: locate(canvases[index]!, index), variant }, host.signal)))
          if (results.some(result => !result) || host.signal.aborted) return
          stages = results as Stage[]
          view.span = list[0].span ?? list[0].period
          view.draw(0, 0)
          host.next(() => view.ready = true)
        })
        .catch(report)
    },
    sync() {
      size.sync()
      const to = +options.day()
      if (!view.ready || to === fade.to) return
      Promise.all(stages.map(stage => stage.load(to ? 'day' : 'night'))).then(() => {
        if (+options.day() !== to || to === fade.to || host.signal.aborted) return
        fade = { from: mix(), to, start: performance.now() }
        resizeScene()
      }, report)
    },
    draw(time: number, amount: number) {
      const t = progress()
      const value = mix(t)
      for (const stage of stages) {
        stage.mix = value
        stage.draw(time, amount)
      }
      if (fade.from !== fade.to && t < 1) options.redraw()
    },
  }

  return view
}

/** Whether the host is on (or near) the screen. */
const inView = (host: Host) => {

  const view = { visible: false }

  if (dom(host) && typeof IntersectionObserver != 'undefined') {
    const observer = new IntersectionObserver(entries => {
      const visible = entries.at(-1)!.isIntersecting
      if (visible !== view.visible) host.next(() => view.visible = visible)
    }, { rootMargin: '80px' })
    observer.observe(host)
    host.signal.addEventListener('abort', () => observer.disconnect())
  }

  return view
}
