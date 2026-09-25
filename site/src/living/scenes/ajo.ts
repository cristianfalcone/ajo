import { breeze, place, type Point, type Pose, type Scene } from '../stage'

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
const cycle = (cycles: number, time: number, phase = 0) => 2 * Math.PI * cycles * time / period + phase

const anchor: Point = [225.6, 620]   // where the string is staked in the dune
const bridle: Point = [448, 296]     // the ring the string is tied to
const exit: Point = [439.2, 324]     // where the painted string leaves its knot
const knot: Point = [614.4, 365.6]   // where the tail hangs from the kite

/** The kite rides the wind window: gusts raise it about the anchor, and it drifts in a slow figure eight. */
const kite = (time: number, amount: number): Pose => {
  const lift = -0.03 * gust(time - 0.4) * amount
  const c = Math.cos(lift), s = Math.sin(lift)
  const [ax, ay] = anchor, [bx, by] = bridle
  const x = ax + c * (bx - ax) - s * (by - ay) + 5 * Math.sin(cycle(2, time, 0.9)) * amount
  const y = ay + s * (bx - ax) + c * (by - ay) + 2.2 * Math.sin(cycle(4, time, 0.3)) * amount
  // It banks into its drift, and the sail trembles a little.
  const bank = (0.04 * Math.cos(cycle(2, time, 0.9)) + 0.008 * Math.sin(cycle(9, time))) * amount
  return { pivot: bridle, offset: [x - bx, y - by], angle: lift + bank }
}

/** How far a point on the kite has moved from where it was painted. */
const moved = (point: Point, time: number, amount: number): Point => {
  const [x, y] = place(kite(time, amount), point)
  return [x - point[0], y - point[1]]
}

export default {
  size: [880, 848],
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
    { image: 'string', field: 'string-field', follow: (time, amount) => moved(exit, time, amount) },
    {
      image: 'tail',
      field: 'tail-field',
      pose: (time, amount) => ({ pivot: knot, offset: moved(knot, time, amount), angle: 0 }),
      // Stronger wind lifts the tail toward horizontal; it trails the kite's drift.
      swing: { pivot: knot, angle: (time, amount) => (-0.07 * gust(time - 0.8) - 0.03 * Math.cos(cycle(2, time, 0.1))) * amount },
      flutter: { amplitude: 7, wavelengths: 1.1, cycles: 12, growth: 1.4, axis: [0.88, -0.48] },
    },
    { image: 'kite', pose: kite },
    { image: 'stars', twinkle: { stars: [[348.8, 124.8, 40, 0], [738.4, 316.8, 32, 0.37]], size: 0.12, cycles: 2 } },
  ],
} satisfies Scene
