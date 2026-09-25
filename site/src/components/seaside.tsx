import type { Stateful } from 'ajo'
import { media, visibility } from 'ajo-cloves'
import { clock, inView, painting } from '../living/cloves'
import { sizes } from './art'

/** The painted pieces of the scene, back to front; the page's CSS places each one. */
const far = ['hero-moon', 'hero-sea', 'hero-headland', 'hero-pier', 'hero-bottle', 'hero-kite', 'hero-dune']
const near = ['hero-grass-left', 'hero-grass-right']

const poster = (asset: string) => (
  <img key={asset} data-asset={asset} class={asset} src={`/art/${asset}.webp`} width={sizes[asset][0]} height={sizes[asset][1]} alt="" decoding="async" />
)

/**
 * The home page's night by the sea. Its pieces are posters laid out by CSS, so
 * the composition renders on the server and stays still for reduced motion;
 * WebGL then takes over the same pixels, from the far sea to the dune, and
 * the grass and kite string in front of us, with one clock that never loops.
 */
const Seaside: Stateful<{}, 'div'> = function* () {

  let back: HTMLCanvasElement | null = null
  let front: HTMLCanvasElement | null = null

  const still = media(this, { query: () => '(prefers-reduced-motion: reduce)' })
  const page = visibility(this)
  const seen = inView(this)
  const art = painting(this, { canvases: () => [back, front], name: () => 'hero' })
  const time = clock(this, {
    span: () => art.span,
    active: () => art.ready && !still.matches && page.visible && seen.visible,
    frame: art.draw,
  })

  while (true) {
    still.sync()
    if (seen.visible && !still.matches) art.load()
    time.sync()
    const ready = art.ready ? 'true' : undefined
    yield (
      <>
        <div class="seaside-far" data-covered={ready}>
          {far.map(poster)}
          <canvas ref={el => back = el} data-ready={ready} />
        </div>
        <div class="seaside-near" data-covered={ready}>
          {near.map(poster)}
          <canvas ref={el => front = el} data-ready={ready} />
        </div>
      </>
    )
  }
}

Seaside.attrs = { class: 'seaside', 'aria-hidden': 'true' }

export default Seaside
