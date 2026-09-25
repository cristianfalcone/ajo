import { breeze, place, type Point, type Pose, type Scene } from '../stage'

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
const tau = 2 * Math.PI
const cycle = (cycles: number, time: number, phase = 0) => tau * cycles * time / period + phase

const hoist: Point = [744.9, 78.1]   // where the pennant is tied to its pole
const hull: Point = [682.8, 368.8]   // the boat's center at the waterline
const bow: Point = [612, 345.4]      // where the mooring line meets the boat
const perch: Point = [106.1, 230.6]  // the gull's eye, on its post

const boat = (time: number, amount: number): Pose => ({
  pivot: hull,
  offset: [0, 1.3 * Math.sin(cycle(3, time)) * amount],
  angle: 0.012 * Math.sin(cycle(3, time, 0.9)) * amount,
})

// The gull's flight, in seconds of the loop.
const bezier = (points: Point[], t: number): Point => {
  const [a, b, c, d] = points, u = 1 - t
  return [0, 1].map(i => u * u * u * a[i] + 3 * u * u * t * b[i] + 3 * u * t * t * c[i] + t * t * t * d[i]) as Point
}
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

export default {
  size: [880, 522],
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
      follow: (time, amount) => { const [x, y] = place(boat(time, amount), bow); return [x - bow[0], y - bow[1]] },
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
      sprite: { frames: 9, frame: (time, amount) => amount > 0.4 ? flight(time).frame : 0 },
      pose: (time, amount) => {
        const { at, pitch } = flight(time)
        return { pivot: perch, offset: [(at[0] - perch[0]) * amount, (at[1] - perch[1]) * amount], angle: pitch * amount }
      },
    },
  ],
} satisfies Scene
