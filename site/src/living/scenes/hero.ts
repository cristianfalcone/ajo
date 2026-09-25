import { gull, type Perch } from '../gull'
import { breeze, place, type Point, type Pose, type Scene, type Space } from '../stage'

/**
 * The home page's night by the sea: every layer of the ecosystem in one view.
 * Nothing loops. Rates are cycles per 16 seconds, as in the chapter paintings,
 * but no two share a common period, every visit draws new phases, and the gull
 * plans its own day. Coordinates are art pixels of each painting.
 */
const period = 16
const phase = () => Math.random() * 2 * Math.PI
const cycle = (cycles: number, time: number, offset = 0) => 2 * Math.PI * cycles * time / period + offset

/** One wind for the whole scene; gusts cross it from left to right at `speed` px/s. */
const wind: Scene['wind'] = [[0.5, 0.83, phase()], [0.3, 1.71, phase()], [0.2, 2.93, phase()], [0.12, 4.37, phase()]]
const speed = 320
const gust = breeze(wind, period)
const gustAt = (time: number, x: number) => gust(time - x / speed)

// The kite: its bridle knot, where the tail hangs and the string is tied.
const knot: Point = [732, 386]
const kite = (time: number, amount: number, space: Space): Pose => {
  const k = space.scale('hero-kite') * amount
  const [x] = space.at('hero-kite', knot)
  const lift = gustAt(time, x)
  const offset: Point = [
    k * (40 * Math.sin(cycle(0.61, time, seeds[0])) + 16 * Math.sin(cycle(1.37, time, seeds[1]))),
    k * (22 * Math.sin(cycle(1.22, time, seeds[0])) - 46 * lift),
  ]
  const bank = amount * (0.05 * Math.cos(cycle(0.61, time, seeds[0])) + 0.012 * Math.sin(cycle(7.3, time)) - 0.025 * lift)
  return { pivot: space.at('hero-kite', knot), offset, angle: bank }
}
const seeds = [phase(), phase(), phase(), phase()]

/** How far a point on the kite has moved, in scene units. */
const moved = (point: Point, time: number, amount: number, space: Space): Point => {
  const at = space.at('hero-kite', point)
  const [x, y] = place(kite(time, amount, space), at)
  return [x - at[0], y - at[1]]
}

// The lamp turns once every 11 seconds.
const turn = (time: number) => 2 * Math.PI * time / 11

// Where the gull likes to sit, on the pier (feet points), and how tall its frame is there.
const perch = (point: Point): Perch => ({ asset: 'hero-pier', point, height: 130 })
const perches = [perch([221, 472]), perch([313, 453]), perch([578, 466]), perch([436, 181]), perch([862, 101]), perch([1370, 179]), perch([1472, 87])]
const bird = gull(perches, { eye: [0.131, -0.395], size: 0.12 })

// The strip's cell is 160 × 200 with the eye at (128.7, 108.8); one scene unit per strip pixel.
const cell = { size: [160, 200] as Point, eye: [128.71, 108.84] as Point }

const back: Scene = {
  period,
  span: Infinity,
  wind,
  boxes: { 'hero-gull': () => [0, 0, ...cell.size] },
  layers: [
    { asset: 'hero-moon', image: 'ground' },
    {
      asset: 'hero-sea',
      image: 'ground',
      field: 'ground-field',
      wobble: { amplitude: 2.4, wavelength: 11, cycles: 9.3 },
      glint: 0.55,
    },
    { asset: 'hero-headland', image: 'ground', field: 'ground-field', light: { strength: 0.9, cycles: 9.7, sharpness: 0.9 } },
    {
      asset: 'hero-headland',
      image: 'ground',
      beam: { origin: [1201, 182], reach: 2600, spread: 0.055, glare: 90, turn: time => turn(time) },
    },
    {
      asset: 'hero-pier',
      image: 'ground',
      field: 'ground-field',
      wobble: { amplitude: 2.6, wavelength: 10, cycles: 11.4 },
      light: { strength: 0.35, cycles: 8.6, sharpness: 0 },
    },
    {
      asset: 'hero-pier',
      image: 'signal',
      field: 'signal-field',
      light: { strength: 0.8, cycles: 5.2, sharpness: 1, pulse: { center: [1357, 388], wavelength: 30 } },
    },
    {
      asset: 'hero-pier',
      image: 'flag',
      field: 'flag-field',
      swing: { pivot: [1486, 170], angle: (time, amount, space) => -0.06 * gustAt(time, space.at('hero-pier', [1486, 170])[0]) * amount },
      flutter: { amplitude: 5, wavelengths: 1.3, cycles: 14.6, growth: 1.2, axis: [0, 1] },
    },
    {
      asset: 'hero-bottle',
      image: 'ground',
      // it rides the swell: bobbing, rolling a little, and drifting to and fro
      pose: (time, amount, space) => {
        const k = space.scale('hero-bottle') * amount
        return {
          pivot: space.at('hero-bottle', [402, 646]),
          offset: [k * 40 * Math.sin(cycle(0.29, time, seeds[2])), k * (9 * Math.sin(cycle(3.1, time, seeds[3])) + 4 * Math.sin(cycle(5.3, time)))],
          angle: amount * (0.05 * Math.sin(cycle(3.1, time, seeds[3] + 1.2)) + 0.02 * Math.sin(cycle(1.9, time))),
        }
      },
    },
    {
      asset: 'hero-kite',
      image: 'tail',
      field: 'tail-field',
      pose: (time, amount, space) => ({ pivot: space.at('hero-kite', knot), offset: moved(knot, time, amount, space), angle: 0 }),
      swing: { pivot: knot, angle: (time, amount, space) => (-0.08 * gustAt(time, space.at('hero-kite', knot)[0] + 40) - 0.03 * Math.cos(cycle(0.61, time, seeds[0]))) * amount },
      flutter: { amplitude: 9, wavelengths: 1.1, cycles: 12.7, growth: 1.4, axis: [0.9, -0.44] },
    },
    { asset: 'hero-kite', image: 'kite', pose: kite },
    {
      asset: 'hero-gull',
      image: 'gull',
      sprite: { frames: 8, frame: (time, _amount, space) => bird(time, space).frame },
      pose: (time, _amount, space) => {
        const { at, height, facing, pitch } = bird(time, space)
        const scale = height / cell.size[1]
        return { pivot: cell.eye, offset: [at[0] - cell.eye[0], at[1] - cell.eye[1]], angle: pitch * facing, scale: [scale * facing, scale] }
      },
      opacity: (time, amount, space) => bird(time, space).visible ? amount : 0,
    },
    // the dune we stand on: its tufts bend as each gust reaches them
    { asset: 'hero-dune', image: 'ground', field: 'ground-field', sway: { amplitude: 5, speed, flicker: 1.2, cycles: 6.7, axis: [0.97, 0.24] } },
  ],
}

/** In front of the dune: the kite's string and tall grass, out of focus, bending in the same wind. */
const front: Scene = {
  period,
  span: Infinity,
  wind,
  layers: [
    {
      asset: 'hero-kite',
      image: 'kite',
      // from the dune right in front of us, where it is thick and out of focus, up to the kite's knot
      thread: {
        from: (_time, _amount, space) => [space.at('hero-kite', knot)[0] - 0.06 * space.size[0], space.size[1] * 1.04],
        to: (time, amount, space) => {
          const [x, y] = space.at('hero-kite', knot), [dx, dy] = moved(knot, time, amount, space)
          return [x + dx, y + dy]
        },
        sag: 0.045,
        width: [3.2, 0.32],
        blur: [4.5, 0.35],
        color: [0.86, 0.75, 0.52],
      },
    },
    { asset: 'hero-grass-left', image: 'ground', field: 'ground-field', sway: { amplitude: 16, speed, flicker: 3, cycles: 6.3, axis: [0.97, 0.24] } },
    { asset: 'hero-grass-right', image: 'ground', field: 'ground-field', sway: { amplitude: 16, speed, flicker: 3, cycles: 7.1, axis: [0.97, 0.24] } },
  ],
}

export default [back, front]
