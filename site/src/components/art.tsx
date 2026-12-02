import type { Stateless } from 'ajo'

/** Intrinsic sizes of the published artwork in /public/art. */
export const sizes: Record<string, [number, number]> = {
  ajo: [880, 848],
  kit: [880, 522],
  engine: [880, 778],
  server: [880, 857],
  cloves: [880, 649],
  path: [1400, 746],
  'hero-moon': [400, 400],
  'hero-sun': [400, 400],
  'hero-sea': [2172, 724],
  'hero-headland': [1536, 1024],
  'hero-pier': [1774, 887],
  'hero-bottle': [900, 900],
  'hero-kite': [1024, 1536],
  'hero-grass-left': [512, 768],
  'hero-dune': [2172, 724],
  'hero-grass-right': [512, 768],
  'mascot-lantern': [760, 614],
  'mascot-spyglass': [760, 399],
  'mascot-book': [760, 706],
}

/** Paintings of the sea at night that also have a day version, published as `<name>-day`. */
export const daily = new Set(['ajo', 'kit', 'engine', 'server', 'cloves', 'path', 'hero-sea', 'hero-headland', 'hero-pier', 'hero-bottle', 'hero-kite', 'hero-dune', 'hero-grass-left', 'hero-grass-right'])

type Args = { name: string; alt?: string; class?: string; eager?: boolean }

/**
 * A painted illustration, decorative unless it is given alt text. Night by the
 * sea belongs to the dark theme and day to the light one: a painting with both
 * versions renders both, CSS shows the one for the theme, and since both load
 * lazily the hidden one is not fetched until the theme turns.
 */
export const Art: Stateless<Args & { asset?: boolean }> = ({ name, alt = '', class: css = 'art', eager, asset }) => {
  const [width, height] = sizes[name] ?? [900, 900]
  const both = daily.has(name)
  const image = (hour: 'night' | 'day') => (
    <img
      class={css || undefined}
      src={`/art/${hour === 'day' ? `${name}-day` : name}.webp`}
      width={width}
      height={height}
      alt={alt}
      loading={eager && !both ? 'eager' : 'lazy'}
      decoding="async"
      fetchpriority={eager ? 'high' : undefined}
      data-asset={asset ? name : undefined}
      data-hour={both ? hour : undefined}
    />
  )
  return both ? <>{image('night')}{image('day')}</> : image('night')
}

/** A few gilded four-point stars; positions are percentages of the parent. */
export const Stars: Stateless<{ points: [number, number, number][] }> = ({ points }) => (
  <div class="stars" aria-hidden="true">
    {points.map(([x, y, size], index) => (
      <svg key={index} xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" style={`left:${x}%;top:${y}%;width:${size}px;height:${size}px;animation-delay:${(index * 1.37) % 5}s`}>
        <path d="M12 0C12.9 7.6 16.4 11.1 24 12C16.4 12.9 12.9 16.4 12 24C11.1 16.4 7.6 12.9 0 12C7.6 11.1 11.1 7.6 12 0Z" />
      </svg>
    ))}
  </div>
)

/** An SVG shape in a box 1440 wide, as a CSS image for masks. */
export const shape = (d: string, height: number) =>
  `url("data:image/svg+xml,${encodeURIComponent(`<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 1440 ${height}' preserveAspectRatio='none'><path d='${d}'/></svg>`)}")`

/** The dune's crest, in a 1440 × 240 box. */
const crest = 'M0 196C300 214 620 196 900 142C1120 100 1300 58 1440 36'

/** The gold wall of the reference photograph, as a satin dune rising across the blue. */
export const Dune = () => (
  <div class="dune" aria-hidden="true">
    <div class="dune-body" style={`--crest: ${shape(crest + 'V240H0Z', 240)}`} />
    <svg xmlns="http://www.w3.org/2000/svg" class="dune-edge" viewBox="0 0 1440 240" preserveAspectRatio="none">
      <path d={crest} vector-effect="non-scaling-stroke" />
    </svg>
  </div>
)
