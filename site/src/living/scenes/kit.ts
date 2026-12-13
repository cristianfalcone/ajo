import { bezier, breeze, cycle, moved, place, type Point, type Pose, type Scene } from '../stage'
import { samples, sheet, type Diagram } from '../diagram'
import { pier } from '../pier'

/**
 * The pier at night. Lanterns burn with a flame's unsteady light, and each
 * reflection flickers with the lantern above it while ripples bend it; the
 * signal over the last cabin pulses outward like a live update. The pennant
 * streams in the gusts, the boat rocks on its mooring line, and the gull takes
 * off, crosses the sky over the roofs, and comes gliding back to its post.
 * Coordinates are art pixels of the 880 × 522 layers.
 */
const period = 16
const wind: Scene['wind'] = [[0.5, 1, 0.8], [0.3, 2, 2.2], [0.2, 3, 4.4]]
const gust = breeze(wind, period)
const wave = cycle(period)

const hoist: Point = [744.9, 78.1]   // where the pennant is tied to its pole
const hull: Point = [682.8, 368.8]   // the boat's center at the waterline
const bow: Point = [612, 345.4]      // where the mooring line meets the boat
const perch: Point = [106.1, 230.6]  // the gull's eye, on its post

const boat = (time: number, amount: number): Pose => ({
  pivot: hull,
  offset: [0, 1.3 * Math.sin(wave(3, time)) * amount],
  angle: 0.012 * Math.sin(wave(3, time, 0.9)) * amount,
})

// The gull's flight, in seconds of the loop.
const clamp = (t: number) => Math.min(1, Math.max(0, t))

const away: Point[] = [perch, [130, 110], [420, 10], [940, 24]]
const back: Point[] = [[-50, 100], [30, 100], [80, 205], perch]
const takeoff = 3, gone = 7, arrive = 9.6, land = 13.1

/** Frames of the strip: 0 painted perch, 1 glide, 2 to 5 wingbeat, 6 flare, 7 touchdown. */
const flap = (time: number) => 2 + Math.floor(time / 0.085) % 4

const flight = (time: number): { at: Point; frame: number; pitch: number } => {
  if (time < takeoff || time >= land + 0.25) {
    // perched; after touching down it settles with a small dip
    const settle = time >= land + 0.25 ? Math.exp(-(time - land - 0.25) * 5) * Math.sin((time - land - 0.25) * 18) : 0
    return { at: [perch[0], perch[1] + 1.2 * settle], frame: 0, pitch: 0 }
  }
  if (time < gone) {
    const t = clamp((time - takeoff) / (gone - takeoff))
    const at = bezier(away, t * t * (1.6 - 0.6 * t))  // gathers speed as it leaves
    const frame = time < takeoff + 0.18 ? 7 : time - takeoff < 1.9 || (time - takeoff > 2.6 && time - takeoff < 3.2) ? flap(time) : 1
    return { at, frame, pitch: -0.18 * (1 - t) }
  }
  if (time < arrive) return { at: [-80, 100], frame: 1, pitch: 0 }
  const t = clamp((time - arrive) / (land - arrive))
  const at = bezier(back, 1 - (1 - t) * (1 - t))  // brakes into the landing
  const frame = time > land - 0.2 ? 7 : time > land - 0.55 ? 6 : time - arrive < 0.7 ? flap(time) : 1
  return { at, frame, pitch: 0.12 * t }
}

const bird = (time: number, amount: number): Pose => {
  const { at, pitch } = flight(time)
  return { pivot: perch, offset: [(at[0] - perch[0]) * amount, (at[1] - perch[1]) * amount], angle: pitch * amount }
}

export const diagram: Diagram = (canvas, time, amount, day) => {
  const pen = sheet(canvas, 522, day, time, 90)
  if (!pen) return
  const { project: p, path, dashed, dot, label, ink, gold, accent } = pen
  const position = (t: number) => place(bird(t, amount), perch)
  const [x, y] = position(time)
  pen.clip(() => {
    pier(pen, time, boat(time, amount), bow)
    // Wing tips follow the same beat and glide frames as the painted sprite.
    const { frame, pitch } = flight(time)
    if (time >= gone && time < arrive) return
    const wing = [0, 7, 24, 9, -12, 6, 23, 4][frame]
    const at = (dx: number, dy: number, z = 0) =>
      p(x + dx * Math.cos(pitch) - dy * Math.sin(pitch), y + dx * Math.sin(pitch) + dy * Math.cos(pitch), z)
    path([at(9, 1), at(0, 0), at(-8, 6), at(-29, 10), at(-13, 11), at(0, 6), at(0, 0)], ink, 1, 1.5, pen.paper)
    if (frame) for (const side of [-1, 1]) {
      path([at(-8, 6), at(-12, -wing / 2, 17 * side), at(-20, -wing, 40 * side), at(-18, 7)], ink, 0.95, 1.3)
    }
  })

  const returning = time >= arrive && time < land
  const curve = returning ? back : away
  const points = curve.map(([x, y]) => p(x, y))
  dashed(points, 0.56)
  for (const pt of points) dot(pt, 3, ink)
  path(samples(64, u => p(...bezier(curve, u))), accent, 0.8, 1.4)
  if (time < gone || time >= arrive) {
    const head = p(x, y)
    const start = returning ? arrive : takeoff
    if (time > start && time < (returning ? land : gone)) {
      pen.trail(age => p(...position(time - age)), Math.min(1, time - start))
      // The tangent is a tenth of a second of travel at the gull's current velocity.
      const dt = Math.min(0.01, time - start)
      const [a, b] = position(time - dt)
      const vx = (x - a) / dt, vy = (y - b) / dt
      path([head, p(x + vx / 10, y + vy / 10)], gold, 1, 1.8)
      label([152, 546], 'v = ' + Math.hypot(vx, vy).toFixed(1) + ' px/s', ink, 'center')
    }
    dot(head, 11, gold, 0.22)
    dot(head, 4)
    dashed([head, [head[0], -20]], 0.62, gold)
    label([440, -56], `B(t) = (${x.toFixed(1)}, ${y.toFixed(1)})`, gold, 'center')
  }
  pen.seam()
}

export default {
  period,
  wind,
  layers: [
    {
      image: 'ground',
      field: 'ground-field',
      wobble: { amplitude: 1.6, wavelength: 9, cycles: 12 },
      light: { strength: 0.35, cycles: 9, sharpness: 0 },
    },
    { image: 'signal', field: 'signal-field', light: { strength: 0.8, cycles: 6, sharpness: 1, pulse: { center: [686.5, 201.6], wavelength: 24 } } },
    {
      image: 'rope',
      field: 'rope-field',
      follow: (time, amount) => moved(boat(time, amount), bow),
    },
    { image: 'boat', pose: boat },
    {
      image: 'flag',
      field: 'flag-field',
      swing: { pivot: hoist, angle: (time, amount) => -0.05 * gust(time - 0.3) * amount },
      flutter: { amplitude: 3.2, wavelengths: 1.3, cycles: 14, growth: 1.2, axis: [0, 1] },
    },
    {
      image: 'gull',
      sprite: { frame: (time, amount) => amount > 0.4 ? flight(time).frame : 0 },
      pose: bird,
    },
  ],
} satisfies Scene
