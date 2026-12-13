import type { Stateful } from 'ajo'
import { clamp, dom, move } from 'ajo-cloves'
import { living, type Name } from '../living/cloves'
import { Art, sizes } from './art'

type Args = {
  name: Name
  label: string
  alt: string
  class?: string
  mode?: 'hover' | 'loop'
}

/** A new painting owns a new pair of canvases, even on a client-side route change. */
export default (args: Args) => <Study key={args.name} {...args} attr:class={`study ${args.class ?? ''}`} />

const Study: Stateful<Args, 'figure'> = function* ({ name, mode = 'hover', alt, label }) {
  const [, height] = sizes[name]
  let paint: HTMLCanvasElement | null = null
  let lines: HTMLCanvasElement | null = null
  let pointed = false
  let pointer = 0
  let focused = false
  let introduced = false
  let cut = 0
  let origin = 0
  let moved = false
  let animation = 0

  const art = living(this, {
    canvases: () => [paint],
    name,
    diagram: () => lines && { canvas: lines, cut: cut / 100, pointer },
    moving: () => mode === 'loop' || pointed || focused,
  })

  const stop = () => cancelAnimationFrame(animation)
  const reveal = (value: number, duration = 0) => {
    stop()
    const from = cut, to = clamp(value, 0, 100)
    if (!duration || art.still) return this.next(() => cut = to)
    const start = performance.now()
    const slide = (now: number) => {
      const t = art.still ? 1 : clamp((now - start) / duration, 0, 1)
      this.next(() => cut = t === 1 ? to : from + (to - from) * t * t * (3 - 2 * t))
      if (t < 1) animation = requestAnimationFrame(slide)
    }
    animation = requestAnimationFrame(slide)
  }
  if (dom(this)) this.signal.addEventListener('abort', stop)

  const drag = move(this, {
    onStart: () => { stop(); origin = cut; moved = false },
    onMove: ({ dx, dy }) => {
      if (!moved && Math.hypot(dx, dy) < 4) return
      moved = true
      reveal(origin + 100 * dx / paint!.clientWidth)
    },
    onEnd: ({ canceled }, event) => {
      if (canceled) return reveal(origin)
      if (!moved && 'clientX' in event) {
        const { left, width } = paint!.getBoundingClientRect()
        reveal(100 * (event.clientX - left) / width, 280)
      }
    },
  })

  const adjust = (event: KeyboardEvent) => {
    if (event.altKey || event.ctrlKey || event.metaKey) return
    const value = Math.round(cut)
    switch (event.key) {
      case 'Home': reveal(0); break
      case 'End': reveal(100); break
      case 'ArrowLeft': case 'ArrowDown': reveal(value - 1); break
      case 'ArrowRight': case 'ArrowUp': reveal(value + 1); break
      case 'PageDown': reveal(value - 10); break
      case 'PageUp': reveal(value + 10); break
      default: return
    }
    event.preventDefault()
  }

  while (true) {
    art.sync()
    if (art.model && !introduced) {
      introduced = true
      const split = (mode === 'loop' ? 50 : 35) + (name === 'ajo' ? 12 : 0)
      if (art.still) cut = split
      else reveal(split, 1100)
    }
    const percent = Math.round(cut)
    yield (
      <div class="living" role={art.model ? 'slider' : 'img'}
        aria-label={art.model ? `${label} geometry` : alt}
        aria-description={art.model ? alt : undefined}
        aria-valuenow={art.model ? percent : undefined}
        aria-valuetext={art.model ? `${percent}% geometry` : undefined}
        tabIndex={art.model ? 0 : undefined}
        style={`aspect-ratio: 1280 / ${height + 200}; --cut: ${cut / 100}`}
        data-model={art.model ? 'true' : undefined}
        set:onkeydown={art.model ? adjust : undefined}
        set:onfocus={event => this.next(() => focused = (event.currentTarget as HTMLElement).matches(':focus-visible'))}
        set:onblur={() => this.next(() => focused = false)}
        set:onpointerdown={event => { if (art.model) drag.start(event) }}
        set:onpointermove={event => {
          if (event.pointerType === 'mouse' && !event.buttons) pointer = 2 * event.offsetX / lines!.clientWidth - 1
        }}
        set:onpointerenter={() => this.next(() => pointed = true)}
        set:onpointerleave={() => this.next(() => { pointed = false; pointer = 0 })}>
        <div class="living-paint" style={`aspect-ratio: 880 / ${height}`}>
          <Art name={name} eager={mode === 'loop'} class="" asset />
          <canvas ref={el => paint = el} aria-hidden="true" data-ready={art.ready ? 'true' : undefined} />
        </div>
        <canvas class="model" ref={el => lines = el} aria-hidden="true" />
      </div>
    )
  }
}

Study.is = 'figure'
