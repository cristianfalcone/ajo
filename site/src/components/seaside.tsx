import type { Stateful } from 'ajo'
import { dom } from 'ajo-cloves'
import { living } from '../living/cloves'
import { Art, sizes } from './art'

/** The painted pieces of the scene, back to front; the page's CSS places each one. */
export const far = ['hero-sea', 'hero-headland', 'hero-pier', 'hero-bottle', 'hero-kite', 'hero-dune']
export const near = ['hero-grass-left', 'hero-grass-right']

const poster = (asset: string) => <Art name={asset} class={asset} asset />

/** The moon and the sun hang in the sky behind the painted sea, which hides them as they set. */
const sky = (body: 'moon' | 'sun') => (
  <img class={`hero-${body}`} data-hour={body === 'sun' ? 'day' : 'night'} src={`/art/hero-${body}.webp`} width={sizes[`hero-${body}`][0]} height={sizes[`hero-${body}`][1]} alt="" decoding="async" />
)

/**
 * The home page's sea, at night in the dark theme and by day in the light one.
 * Its pieces are posters laid out by CSS, so the composition renders on the
 * server and stays still for reduced motion; WebGL then takes over the same
 * pixels, from the far sea to the dune, and the grass and kite string in front
 * of us, with one clock that never loops. When the theme turns, the scene
 * cross-fades to the other hour while the moon sets and the sun rises (or the
 * other way round).
 */
const Seaside: Stateful<{}, 'div'> = function* () {

  let back: HTMLCanvasElement | null = null
  let front: HTMLCanvasElement | null = null
  let shown = false
  let hour: boolean | undefined
  let turn: 'day' | 'night' | undefined

  // The night appears all at once, gently, when its paintings are ready (or after a few seconds regardless).
  if (dom(this)) queueMicrotask(() => {
    const images = [...this.querySelectorAll('img')].filter(img => img.getClientRects().length).map(img => img.decode().catch(() => {}))
    const late = new Promise(resolve => setTimeout(resolve, 4000))
    Promise.race([Promise.all(images), late]).then(() => this.next(() => shown = true))
  })

  const art = living(this, { canvases: () => [back, front], name: 'hero', moving: () => true })

  while (true) {
    art.sync()
    // the sky turns only when the theme does, not when the page opens
    if (dom(this)) {
      if (hour !== undefined && hour !== art.day) turn = art.day ? 'day' : 'night'
      hour = art.day
    }
    const ready = art.ready ? 'true' : undefined
    yield (
      <>
        <div class="seaside-far" data-shown={shown ? 'true' : undefined} data-turn={turn}>
          {sky('moon')}
          {sky('sun')}
          {far.map(poster)}
          <canvas ref={el => back = el} data-ready={ready} />
        </div>
        <div class="seaside-near" data-shown={shown ? 'true' : undefined}>
          {near.map(poster)}
          <canvas ref={el => front = el} data-ready={ready} />
        </div>
      </>
    )
  }
}

Seaside.attrs = { class: 'seaside', 'aria-hidden': 'true' }

export default Seaside
