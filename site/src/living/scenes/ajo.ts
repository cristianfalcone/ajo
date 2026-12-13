import { bezier, breeze, cycle, moved, place, type Point, type Pose, type Scene } from '../stage'
import { samples, sheet, tau, type Diagram } from '../diagram'
import { surface } from '../surface'

/**
 * The kite on the dune. One wind blows from left to right through the whole
 * painting: gusts lift the kite and swing it about its anchor in the sand,
 * the tail streams and flutters from its knot, the string follows the bridle,
 * and the grass leans as each gust crosses the dune. Waves climb the beach on
 * their own, slower rhythm. Coordinates are art pixels of the 880 × 848 layers.
 */
const period = 16
const wind: Scene['wind'] = [[0.55, 1, 0.3], [0.3, 2, 1.7], [0.15, 3, 4.1]]
const gust = breeze(wind, period)
const wave = cycle(period)

const anchor: Point = [225.6, 620]   // where the string is staked in the dune
const bridle: Point = [448, 296]     // the ring the string is tied to
const exit: Point = [439.2, 324]     // where the painted string leaves its knot
const knot: Point = [614.4, 365.6]   // where the tail hangs from the kite

/** The kite rides the wind window: gusts raise it about the anchor, and it drifts in a slow figure eight. */
const kite = (time: number, amount: number): Pose => {
  const lift = -0.03 * gust(time - 0.4) * amount
  const c = Math.cos(lift), s = Math.sin(lift)
  const [ax, ay] = anchor, [bx, by] = bridle
  const x = ax + c * (bx - ax) - s * (by - ay) + 5 * Math.sin(wave(2, time, 0.9)) * amount
  const y = ay + s * (bx - ax) + c * (by - ay) + 2.2 * Math.sin(wave(4, time, 0.3)) * amount
  // It banks into its drift, and the sail trembles a little.
  const bank = (0.04 * Math.cos(wave(2, time, 0.9)) + 0.008 * Math.sin(wave(9, time))) * amount
  return { pivot: bridle, offset: [x - bx, y - by], angle: lift + bank }
}

const swing = (time: number, amount: number) => (-0.07 * gust(time - 0.8) - 0.03 * Math.cos(wave(2, time, 0.1))) * amount
const dune = surface(707, (x, z) => 173 * Math.exp(-(((x + 182) / 210) ** 2 + (z / 152) ** 2)))

export const diagram: Diagram = (canvas, time, amount, day) => {
  const pen = sheet(canvas, 848, day, time)
  if (!pen) return
  const { project: p, path, dashed, dot, label, ink, gold, accent } = pen
  const pose = kite(time, amount)
  const [bx, by] = place(pose, bridle)
  const [ax, ay] = anchor
  const angle = Math.atan2(ay - by, bx - ax)
  const at = p(ax, ay), ring = p(bx, by)

  pen.clip(() => {
    dune(pen, time)
    // Both spars bend slightly. Depth is greatest at the center of the sail.
    const sail = (u: number, v: number) => {
      const x = 428 + 318 * u + v * (20 - 151.6 * u) - 12 * v * (1 - v)
      const y = 54 + 67 * u + (242 + 2.6 * u) * v - 50 * u * (1 - u)
      const z = 58 * Math.sin(Math.PI * u) * Math.sin(Math.PI * v)
      return p(...place(pose, [x, y]), z)
    }
    for (let i = 0; i <= 8; i++) {
      path(samples(16, u => sail(u, i / 8)), ink, i % 8 ? 0.55 : 1)
      path(samples(16, v => sail(i / 8, v)), ink, i % 8 ? 0.55 : 1)
    }
    for (const u of [0.14, 0.23, 0.32]) dot(sail(u, 0.07), 4)
    for (const u of [0, 1]) path(samples(16, v => sail(u ? v : 1 - v, v)), gold, 0.86, 1.4)
    const tail = { pivot: knot, angle: swing(time, amount), offset: moved(pose, knot) }
    const ribbon = (u: number) => {
      const point = u < 0.5 ? bezier([knot, [645, 435], [690, 458], [747, 476]], 2 * u)
        : bezier([[747, 476], [856, 511], [825, 605], [753, 611]], 2 * u - 1)
      return p(...place(tail, point), 32 * Math.sin(tau * u))
    }
    path(samples(46, ribbon), ink, 0.87)
    for (const u of [0.1, 0.29, 0.49, 0.65, 0.83]) {
      const [x, y] = ribbon(u)
      path([[x - 26, y + 4], [x - 13, y + 22], [x + 21, y - 10], [x + 8, y - 22], [x - 26, y + 4]], gold, 0.93)
    }
    const tether = [anchor, [353, 541], [412, 464], [bx, by]] as Point[]
    path(samples(36, u => p(...bezier(tether, u))), ink, 0.93, 1.5)
  })

  dashed([ring, at, p(bx, ay)], 0.78, gold)
  path(samples(20, u => p(ax + 100 * Math.cos(angle * u), ay - 100 * Math.sin(angle * u))), gold, 1, 1.8)
  dot(at, 4)
  dot(ring, 9, gold, 0.25)
  dot(ring, 3)
  const half = angle / 2
  const side = p(ax + 100 * Math.cos(half), ay - 100 * Math.sin(half))
  path([side, [158, 475], [-48, 475]], gold)
  label([-48, 439], 'α = ' + (angle * 360 / tau).toFixed(1) + '°', gold)

  const windAt = (age: number): Point => [257 - age * 19, 242 - gust(time - 0.4 - age) * 71]
  dashed([[-48, 242], [280, 242]], 0.55)
  path(samples(96, t => windAt(period * t)), accent, 0.92, 1.5)
  for (let i = 0; i < 7; i++) dot(windAt(i), 3, gold, 1 - i / 7)
  dashed([windAt(0), ring])
  label([-48, 129], 'w(t) = ' + gust(time - 0.4).toFixed(2))
  pen.seam()
}

export default {
  period,
  wind,
  layers: [
    {
      image: 'ground',
      field: 'ground-field',
      sway: { amplitude: 6, speed: 200, flicker: 1.3, cycles: 7, axis: [0.98, 0.2] },
      swash: { reach: 9, cycles: 2, rise: 0.32, ripple: 1.2, axis: [-0.55, -0.83] },
      glint: 0.55,
    },
    { image: 'string', field: 'string-field', follow: (time, amount) => moved(kite(time, amount), exit) },
    {
      image: 'tail',
      field: 'tail-field',
      pose: (time, amount) => ({ pivot: knot, offset: moved(kite(time, amount), knot), angle: 0 }),
      // Stronger wind lifts the tail toward horizontal; it trails the kite's drift.
      swing: { pivot: knot, angle: swing },
      flutter: { amplitude: 7, wavelengths: 1.1, cycles: 12, growth: 1.4, axis: [0.88, -0.48] },
    },
    { image: 'kite', pose: kite },
    { image: 'stars', twinkle: { stars: [[348.8, 124.8, 40, 0], [738.4, 316.8, 32, 0.37]], size: 0.12, cycles: 2 } },
  ],
} satisfies Scene
