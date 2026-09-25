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
  'hero-sea': [2172, 724],
  'hero-headland': [1536, 1024],
  'hero-pier': [1774, 887],
  'hero-bottle': [900, 900],
  'hero-kite': [1024, 1536],
  'hero-grass-left': [512, 768],
  'hero-dune': [2172, 724],
  'hero-grass-right': [512, 768],
  'mascot-hello': [760, 470],
  'mascot-point': [760, 403],
  'mascot-explain': [760, 435],
  'mascot-lantern': [760, 614],
  'mascot-spyglass': [760, 399],
  'mascot-book': [760, 706],
}

type Args = { name: string; alt?: string; class?: string; eager?: boolean }

/** A painted illustration. Decorative unless it is given alt text. */
export const Art: Stateless<Args> = ({ name, alt = '', class: css, eager }) => {
  const [width, height] = sizes[name] ?? [900, 900]
  return (
    <img
      class={css ?? 'art'}
      src={`/art/${name}.webp`}
      width={width}
      height={height}
      alt={alt}
      loading={eager ? 'eager' : 'lazy'}
      decoding="async"
      fetchpriority={eager ? 'high' : undefined}
    />
  )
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

/** The gold wall of the reference photograph, as a satin dune rising across the blue. */
export const Dune = () => (
  <div class="dune" aria-hidden="true">
    <div class="dune-body" />
    <svg xmlns="http://www.w3.org/2000/svg" class="dune-edge" viewBox="0 0 1440 240" preserveAspectRatio="none">
      <path d="M0 196C300 214 620 196 900 142C1120 100 1300 58 1440 36" vector-effect="non-scaling-stroke" />
    </svg>
  </div>
)
