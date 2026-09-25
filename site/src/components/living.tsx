import type { Stateful } from 'ajo'
import { dom, media, visibility } from 'ajo-cloves'
import { clock, inView, painting, type Name } from '../living/cloves'
import { sizes } from './art'

type Args = {
  name: Name
  alt?: string
  /** `hover`: moves while pointed at or focused. `loop`: moves whenever it is on screen. */
  mode?: 'hover' | 'loop'
  eager?: boolean
  /** Sizes the frame; the painting keeps its own proportions inside it. */
  class?: string
}

/**
 * A painting that comes alive. Its frame has the painting's exact proportions,
 * and the poster and the WebGL canvas both fill it, so they cannot drift apart.
 * The poster renders on the server and stays for reduced motion; near the
 * screen, WebGL takes over the same pixels at rest, and pointing at it (or its
 * loop) only sets it in motion.
 */
export const Living = ({ name, alt, mode, eager, class: css }: Args) => {
  const [width, height] = sizes[name]
  return (
    <span class={`living ${css ?? ''}`} style={`aspect-ratio: ${width} / ${height}; --ratio: ${(width / height).toFixed(4)}`}>
      {/* Keyed by painting: another painting gets its own host (and WebGL context); the same one keeps moving. */}
      <Painting key={name} name={name} alt={alt} mode={mode} eager={eager} />
    </span>
  )
}

const Painting: Stateful<Omit<Args, 'class'>, 'span'> = function* ({ name, mode = 'hover' }) {

  let canvas: HTMLCanvasElement | null = null
  let pointed = false

  const still = media(this, { query: () => '(prefers-reduced-motion: reduce)' })
  const page = visibility(this)
  const seen = inView(this)
  const art = painting(this, { canvases: () => [canvas], name: () => name })
  const time = clock(this, {
    span: () => art.span,
    active: () => art.ready && !still.matches && page.visible && (mode === 'loop' ? seen.visible : pointed),
    frame: art.draw,
  })

  // A painting inside a link wakes when the whole link is pointed at.
  if (mode === 'hover' && dom(this)) queueMicrotask(() => {
    const trigger = this.closest('a') ?? this
    const point = (value: boolean) => () => this.next(() => pointed = value)
    for (const [type, value] of [['pointerenter', true], ['pointerleave', false], ['focusin', true], ['focusout', false]] as const) {
      trigger.addEventListener(type, point(value), { signal: this.signal })
    }
  })

  for (const { alt = '', eager } of this) {
    still.sync()
    if (seen.visible && !still.matches) art.load()
    time.sync()
    yield (
      <>
        <img
          data-asset={name}
          src={`/art/${name}.webp`}
          width={sizes[name][0]}
          height={sizes[name][1]}
          alt={alt}
          loading={eager ? 'eager' : 'lazy'}
          decoding="async"
          data-covered={art.ready ? 'true' : undefined}
        />
        <canvas ref={el => canvas = el} aria-hidden="true" data-ready={art.ready ? 'true' : undefined} />
      </>
    )
  }
}

Painting.is = 'span'
Painting.attrs = { class: 'living-paint' }

export default Living
