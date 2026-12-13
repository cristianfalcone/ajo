import type { Point, Scene } from '../stage'
import { sheet, tau, type Diagram } from '../diagram'
import { bearing, coast, tower } from '../lighthouse'

/**
 * The lighthouse. Its lamp turns once every eight seconds: the beam, painted
 * while it faces us, foreshortens and fades as it swings behind the tower,
 * and the lantern dims with it. The rack's status lights blink on their own,
 * the grass on the islet leans in the wind, and the sea washes the rocks.
 * Coordinates are art pixels of the 880 × 857 layers.
 */
const period = 16
const turns = 2
const glass: Point = [493.7, 176]  // where the beam leaves the lantern

const speed = tau * turns / period
const angle = (time: number) => speed * time
/** 1 while the beam faces us, 0 when it is behind the tower. */
const facing = (time: number) => 0.5 + 0.5 * Math.cos(angle(time))

export const diagram: Diagram = (canvas, time, _amount, day) => {
  const pen = sheet(canvas, 857, day, time)
  if (!pen) return
  pen.clip(() => {
    tower(pen)
    coast(pen, time)
  })
  bearing(pen, angle(time), speed)
  pen.seam()
}

const toward = (rest: number, value: number, amount: number) => rest + (value - rest) * amount

export default {
  period,
  wind: [[0.55, 1, 1.1], [0.3, 2, 0.2], [0.15, 3, 2.6]],
  layers: [
    {
      image: 'ground',
      field: 'ground-field',
      sway: { amplitude: 3.5, speed: 180, flicker: 1, cycles: 7, axis: [0.98, 0.2] },
      swash: { reach: 5, cycles: 2, rise: 0.3, ripple: 1.2, axis: [0, -1] },
      glint: 0.6,
      light: { strength: 0.9, cycles: 11, sharpness: 0.9 },
    },
    { image: 'lamp', field: 'lamp-field', glow: (time, amount) => 0.35 * (facing(time) - 1) * amount },
    {
      image: 'beam',
      pose: (time, amount) => ({
        pivot: glass,
        offset: [0, 0],
        angle: 0,
        scale: [toward(1, 0.55 + 0.45 * facing(time), amount), toward(1, 0.9 + 0.1 * facing(time), amount)],
      }),
      opacity: (time, amount) => toward(1, 0.1 + 0.9 * facing(time) ** 1.5, amount),
    },
    { image: 'stars', twinkle: { stars: [[338.1, 92.6, 29.6, 0.2], [646.6, 328.8, 27.8, 0.6]], size: 0.12, cycles: 2 } },
  ],
} satisfies Scene
