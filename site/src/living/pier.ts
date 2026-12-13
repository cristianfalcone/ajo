import { samples, tau, type Pen } from './diagram'
import { place, type Point, type Pose } from './stage'
import { surface } from './surface'

const water = surface(377, () => 0)

/** Project the pier from the poster's front elevation. The deck recedes behind the shopfronts. */
export function pier(pen: Pen, time: number, boat: Pose, bow: Point) {
  const { project: p, path, dot, ink, gold, paper, accent } = pen
  water(pen, time)
  for (const x of [98, 149, 295, 357, 534, 658, 797]) {
    for (const z of [-114, 0]) {
      path([p(x - 10, 261, z), p(x - 10, 377, z), p(x + 10, 377, z), p(x + 10, 261, z)], ink, 0.8, 1, paper)
      path([p(x + 6, 261, z), p(x + 6, 377, z)], accent)
      dot(p(x, 257, z), 4)
    }
    path([p(x, 291), p(x, 340, -114)])
  }
  for (const z of [-114, 0]) {
    for (const y of [289, 308]) path([p(93, y, z), p(794, y, z)])
  }
  for (let x = 100; x < 810; x += 26) path([p(x, 289), p(x, 289, -114)])
  for (const x of [218, 441, 690]) {
    const center = x === 441
    const top = center ? 84 : 106
    const profile: Point[] = [[x - 66, 288], [x - 66, 159], [x, top], [x + 66, 159], [x + 66, 288]]
    path(profile.map(([x, y]) => p(x, y, -110)))
    for (const [x, y] of profile) path([p(x, y, -110), p(x, y)])
    for (let i = 1; i < 6; i++) {
      const z = -110 * i / 6
      path([p(x, top, z), p(x + 66, 159, z), p(x + 66, 288, z)], accent, 0.54)
    }
    path(profile.map(([x, y]) => p(x, y)), ink, 0.94, 1.35, paper)
    path([p(x - 76, 164), p(x, top - 9), p(x + 76, 164)], gold, 0.9, 2)
    dot(p(x, top - 12), 4)
    const panel = (dx: number, y: number, w: number, h: number) => {
      path([p(x + dx, y), p(x + dx + w, y), p(x + dx + w, y + h), p(x + dx, y + h)], ink, 0.87, 1.2, paper)
    }
    panel(-45, 165, 90, center ? 112 : 90)
    if (center) {
      for (const dx of [-36, 3]) for (let y = 182; y < 265; y += 18) {
        panel(dx, y, 33, 16)
        path([p(x + dx + 12, y + 7), p(x + dx + 21, y + 7)], gold)
      }
    } else if (x === 218) {
      panel(-27, 187, 24, 23)
      for (const y of [188, 198, 208]) path([p(x + 3, y), p(x + 28, y)])
      path([p(x - 27, 225), p(x + 5, 225)], accent, 0.9, 2)
      dot(p(x + 20, 225), 5)
    } else {
      for (const r of [15, 23, 31]) {
        const pulse = 0.7 + 0.3 * Math.sin(tau * (time * 6 / 16 - r / 24))
        path(samples(16, u => p(x + r * Math.cos(u - 0.5), 202 + r * Math.sin(u - 0.5))), gold, pulse, 2)
      }
      dot(p(x, 202), 6)
      path([p(x, 208), p(x, 235), p(x - 14, 235), p(x + 14, 235)])
    }
  }
  for (const [a, b] of [[284, 375], [507, 624]]) {
    for (const y of [180, 225]) path(samples(24, u => p(a + (b - a) * u, y + 136 * u * (1 - u))), gold, 0.9)
    for (let i = 1; i < 7; i++) {
      const u = i / 7, x = a + (b - a) * u, y = 180 + 136 * u * (1 - u)
      path([p(x, y), p(x, y + 45)])
    }
  }

  const rail = (x: number, y: number, z: number) => p(...place(boat, [x, y]), z)
  const plank = (v: number) => samples(24, u =>
    rail(605 + 151 * u + v * (12 - 23 * u), 343 + 34 * v + 28 * u * (1 - u), 46 + (126 - v * 60) * u * (1 - u)))
  path([...plank(0), ...plank(1).reverse()], ink, 1, 1.4, paper)
  for (const v of [0.22, 0.49, 0.76]) path(plank(v), ink, 0.82)
  path(samples(24, u => rail(605 + 151 * u, 343 - 18 * u * (1 - u), 46 - 126 * u * (1 - u))), gold)
  path([p(534, 289), rail(...bow, 46)], gold)
}
