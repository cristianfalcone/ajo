import { place, type Point, type Pose, type Scene } from '../stage'
import { samples, sheet, tau, type Diagram } from '../diagram'
import { surface } from '../surface'

/**
 * The clockwork. The flywheel turns once a loop in the plane its rim is painted
 * in, and the pinion, geared to it, turns twice as fast the other way. A sheen
 * of light passes over the brass, and the tide washes around the bottle.
 * Coordinates are art pixels of the 880 × 778 layers (rim and pinion fitted in
 * art/scenes.py, scaled by 0.78571).
 */
const period = 16
const scale = 0.78571
const art = ([x, y]: Point): Point => [(x - 70) * scale, (y - 190) * scale]

const wheel = { pivot: art([415, 745.3]), plane: { radii: [103.4 * scale, 125.9 * scale] as Point, tilt: 13.3 * Math.PI / 180 } }
const pinion = { pivot: art([484.5, 781.4]), plane: { radii: [46.6 * scale, 55.3 * scale] as Point, tilt: 7.4 * Math.PI / 180 } }

/** Turns whole times per loop, so the loop closes; time itself slows as the scene settles. */
const turning = (part: typeof wheel, turns: number) => (time: number): Pose =>
  ({ ...part, offset: [0, 0], angle: tau * turns * time / period })

const drive = turning(wheel, 1)
const gear = turning(pinion, -2)
const sand = surface(645, (x, z) => 130 * Math.exp(-(((x + 60) / 323) ** 2 + (z / 212) ** 2)))

export const diagram: Diagram = (canvas, time, _amount, day) => {
  const pen = sheet(canvas, 778, day, time)
  if (!pen) return
  const { project: p, path, dashed, dot, label, ink, gold, accent, paper } = pen
  const spin = drive(time), small = gear(time)
  const rim = (pose: Pose, angle: number, radius = 1) => {
    const { tilt, radii: [rx, ry] } = pose.plane!
    const x = rx * Math.cos(angle) * radius, y = ry * Math.sin(angle) * radius
    const [cx, cy] = pose.pivot
    return p(...place(pose, [cx + x * Math.cos(tilt) - y * Math.sin(tilt), cy + x * Math.sin(tilt) + y * Math.cos(tilt)]))
  }
  pen.clip(() => {
    sand(pen, time)
    // A lathe around the bottle's tilted axis, with separate neck and cork.
    const bottle = (y: number, r: number, a: number) => p(430 + 0.31 * y + 0.95 * r * Math.cos(a),
      41 + 0.95 * y - 0.31 * r * Math.cos(a), r * Math.sin(a))
    const profile = [[0, 61], [51, 61], [58, 72], [76, 72], [80, 55], [180, 55],
      [196, 61], [217, 84], [240, 98], [261, 103], [551, 103], [567, 100], [579, 88], [579, 0]]
    for (const [y, r] of profile) path(samples(48, u => bottle(y, r, tau * u)))
    for (let i = 0; i < 16; i++) path(profile.map(([y, r]) => bottle(y, r, tau * i / 16)), ink, 0.54)
    for (const r of [13, 21, 38]) path(samples(36, u => p(477 + r * Math.cos(u * tau), 189 + r * Math.sin(u * tau))), gold)
    for (const dx of [-12, 12]) path([p(395 + dx, 526), p(340 + dx, 227), p(415, 191), p(454, 191)])
    for (const pose of [spin, small]) {
      for (const r of [1, 0.85, 0.22]) path(samples(60, u => rim(pose, u * tau, r)), ink, 0.85, 1.4, paper)
      if (pose === spin) {
        for (let i = 0; i < 6; i++) path([rim(spin, i * tau / 6, 0.22), rim(spin, i * tau / 6, 0.85)], ink, 0.87, 3)
      } else {
        path(samples(88, u => rim(small, tau * u, Math.round(u * 88) % 4 < 2 ? 1.12 : 1)), accent, 1, 1.6)
      }
    }
  })
  for (const pose of [spin, small]) {
    const center = p(...pose.pivot)
    const tip = rim(pose, 0)
    const speed = pose === spin ? drive(1).angle : gear(1).angle
    path([center, tip], gold, 0.96, 1.6)
    dot(center, 3.5)
    dot(tip, 4)
    pen.trail(age => rim(pose, -speed * age), 3)
  }
  dashed([p(...spin.pivot), [90, 236], [-52, 236]])
  label([-52, 206], 'θ = ' + (spin.angle * 360 / tau).toFixed(1) + '°')
  label([-52, 274], 'ω₂ = −2ω₁', gold)
  pen.seam()
}

/** The completed spokes hide as the wheel passes its painted angle, where the painting shows none. */
const completion = (time: number) => {
  const angle = (time / period) % 1
  return Math.min(1, Math.min(angle, 1 - angle) * 16)
}

const sheen = { strength: 0.32, cycles: 2, width: 55, axis: [0.8, -0.6] as Point }

export default {
  period,
  wind: [],
  layers: [
    {
      image: 'ground',
      field: 'ground-field',
      swash: { reach: 6, cycles: 2, rise: 0.35, ripple: 1, axis: [-0.45, -0.9] },
      glint: 0.6,
      sheen,
    },
    { image: 'hidden-spokes', pose: drive, opacity: completion },
    { image: 'spokes', field: 'spokes-field', pose: drive, sheen },
    { image: 'pinion', field: 'pinion-field', pose: gear, sheen },
    { image: 'front', field: 'front-field', sheen },
  ],
} satisfies Scene
