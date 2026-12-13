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
