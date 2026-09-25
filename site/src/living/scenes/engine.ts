import type { Point, Pose, Scene } from '../stage'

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
  ({ ...part, offset: [0, 0], angle: 2 * Math.PI * turns * time / period })

/** The completed spokes hide as the wheel passes its painted angle, where the painting shows none. */
const completion = (time: number) => {
  const angle = (time / period) % 1
  return Math.min(1, Math.min(angle, 1 - angle) * 16)
}

const sheen = { strength: 0.32, cycles: 2, width: 55, axis: [0.8, -0.6] as Point }

export default {
  size: [880, 778],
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
    { image: 'hidden-spokes', pose: turning(wheel, 1), opacity: completion },
    { image: 'spokes', field: 'spokes-field', pose: turning(wheel, 1), sheen },
    { image: 'pinion', field: 'pinion-field', pose: turning(pinion, -2), sheen },
    { image: 'front', field: 'front-field', sheen },
  ],
} satisfies Scene
