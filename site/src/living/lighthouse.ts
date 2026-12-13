import { samples, tau, type Pen } from './diagram'
import { surface } from './surface'

/** Cross-sections of the footing, balcony, lantern and cap, in the poster's coordinates. */
const profiles = [
  [[610, 147], [542, 122], [532, 122], [526, 112]],
  [[262, 80], [248, 94], [236, 94], [233, 88], [225, 64], [210, 54], [145, 54]],
  [[149, 67], [140, 67], [138, 64], [118, 45], [99, 15], [95, 12],
    [89, 16], [79, 13], [74, 6], [70, 3], [29, 0]],
]

export function tower({ project: p, path, dot, accent, ink, gold, paper }: Pen) {
  const rim = (y: number, radius: number, angle: number) => p(440 + Math.sin(angle) * radius, y, Math.cos(angle) * radius)
  const circle = (y: number, r: number) => samples(56, u => rim(y, r, u * tau))
  for (const profile of profiles) {
    for (const [y, r] of profile) path(circle(y, r), ink, 0.72, 1.35)
    for (let i = 0; i < 16; i++) {
      const a = i * tau / 16
      path(profile.map(([y, r]) => rim(y, r, a)), ink, 0.5 + 0.33 * Math.cos(a))
    }
  }

  // Four tapering rack modules. All openings lie in the plane of their face.
  for (let row = 0; row < 4; row++) {
    const slot = (u: number, v: number, back = false) => {
      const r = 54 + (row + v) * 6
      const x = (u * 2 - 1) * r, z = back ? -r : r
      return p(440 + 0.862 * x + 0.507 * z, 263 + (row + 0.96 * v) * 66, 0.862 * z - 0.507 * x)
    }
    for (const v of [0, 1]) {
      path([slot(0, v), slot(0, v, true), slot(1, v, true), slot(1, v)], ink, 0.36)
    }
    for (const u of [0, 1]) {
      path([slot(u, 0), slot(u, 0, true), slot(u, 1, true), slot(u, 1)], ink, 0.75)
      for (const v of [0.32, 0.5, 0.68]) {
        const [x, y] = slot(u, v), [bx, by] = slot(u, v, true)
        path([[x * 0.72 + bx * 0.28, y * 0.72 + by * 0.28], [x * 0.28 + bx * 0.72, y * 0.28 + by * 0.72]], ink, 0.86, 1.8)
      }
    }
    const panel = (left: number, top: number, w: number, h: number) =>
      [slot(left, top), slot(left + w, top), slot(left + w, top + h), slot(left, top + h)]
    path(panel(0, 0, 1, 1), ink, 0.86, 1.4, paper)
    for (const top of [0.12, 0.53]) {
      path(panel(0.09, top, 0.82, 0.33), accent, 0.8, 1, paper)
      for (let i = 0; i < 4; i++) dot(slot(0.19 + i * 0.072, top + 0.17), 1.7, i > row ? ink : gold)
      for (let i = 0; i < 7; i++) {
        const x = 0.53 + i * 0.048
        path([slot(x, top + 0.09), slot(x, top + 0.24)], accent, 0.72)
      }
    }
    for (const v of [0.12, 0.88]) for (const u of [0.04, 0.96]) dot(slot(u, v), 1.45, ink)
  }

  for (const y of [203, 207, 232]) path(circle(y, 89), gold, 0.85, 1.35)
  for (let i = 0; i < 12; i++) {
    const a = i * tau / 12
    path([rim(204, 89, a), rim(234, 89, a)], ink, 0.8, 1.3)
    path([rim(145, 53, a), rim(211, 53, a + tau / 12)], gold, 0.5)
    path([rim(145, 53, a), rim(211, 53, a - tau / 12)], gold, 0.5)
  }
  dot(p(440, 29), 3)
}

/** Project the rotating lamp, its reference circle and the last quarter turn. */
export function bearing(pen: Pen, angle: number, speed: number) {
  const { ctx, project: p, path, gold, ink, dot, label, dashed } = pen
  const origin = p(440, 176)
  const ray = (a: number, r = 347) => p(440 + Math.sin(a) * r, 176, Math.cos(a) * r)
  const tip = ray(angle)
  dashed(samples(100, u => ray(u * tau)), 0.56)
  path(samples(100, u => ray(u * tau, 306)), ink, 0.26)
  for (let i = 0; i < 72; i++) {
    const a = i * tau / 72
    path([ray(a, 347), ray(a, i % 9 ? 355 : 372)], ink, i % 9 ? 0.35 : 0.83)
  }
  const fan = ctx.createLinearGradient(...origin, ...tip)
  fan.addColorStop(0, gold)
  fan.addColorStop(1, 'transparent')
  ctx.fillStyle = fan
  ctx.beginPath()
  ctx.moveTo(...origin)
  for (const pt of samples(16, u => ray(angle + (u - 0.5) * 0.36, 600))) ctx.lineTo(...pt)
  ctx.globalAlpha = 0.34
  ctx.fill()
  path([origin, tip], gold, 0.94, 1.6)
  pen.trail(age => ray(angle - speed * age), tau / (4 * speed))
  // Leave the measured angle at each tick. Skip readings that would cover the lantern.
  const step = tau / 12
  const recent = Math.floor(angle / step)
  for (let i = recent; i > recent - 3; i--) {
    const a = i * step
    const [x, y] = ray(a)
    const age = (angle - a) / step
    const alpha = Math.min(1, age * 5) * (1 - age / 3)
    if (Math.abs(x - origin[0]) < 120) continue
    const offset = y < origin[1] ? -46 : 54
    dot([x, y], 3.2, gold, alpha)
    path([[x, y], [x, y + offset * 0.56]], gold, alpha)
    label([x, y + offset], ((i + 12) % 12) * 30 + '°', gold, 'center', alpha)
  }
  dot(tip, 11, gold, 0.14)
  dot(tip, 4)
  const glow = ctx.createRadialGradient(...origin, 2, ...origin, 86)
  glow.addColorStop(0, '#fff2cc')
  glow.addColorStop(0.28, '#ffc87383')
  glow.addColorStop(1, 'transparent')
  ctx.fillStyle = glow
  ctx.globalAlpha = 1
  ctx.fillRect(origin[0] - 86, origin[1] - 86, 172, 172)
  dot(origin, 6, '#fff4dc')
  path([ray(2.2), [744, 37], [936, 37]], ink, 0.48)
  dot(ray(2.2), 2.5, ink)
  label([746, 11], 'θ = ' + (angle % tau * 360 / tau).toFixed(1) + '°')
  dashed([ray(4.5), [119, 353], [-47, 353]], 0.58)
  dot(ray(4.5), 2.5, ink)
  label([-47, 318], 'θ = ωt')
  label([-47, 388], 'ω = ' + (speed * 360 / tau).toFixed(0) + '°/s', ink, 'left', 0.86)
}

/** Rounded peaks form one height field, so neighboring rocks share a continuous waterline. */
const peaks = [
  [-282, 25, 85, 115], [-193, 53, 99, 189], [-72, -41, 138, 181],
  [-113, 180, 111, 127], [15, 118, 125, 151], [74, 224, 96, 79],
  [152, 0, 84, 120], [250, 104, 88, 75], [332, 0, 59, 47],
]
const height = (x: number, z: number) => {
  let h = 0
  for (const [cx, cz, r, top] of peaks) {
    const d = ((x - cx) ** 2 + (z - cz) ** 2) / (r * r)
    h = Math.max(h, top * Math.max(0, 1 - d * 0.58))
  }
  return h * (1 + 0.05 * Math.sin(x / 15 + z / 9) + 0.04 * Math.sin(x / 8 - z / 23))
}

const island = surface(702, height)

/** Measure a crest in the foreground at the very point plotted on the wave. */
export function coast(pen: Pen, time: number) {
  const { path, dot, dashed, label, gold } = pen
  const sea = island(pen, time)
  const sample = (x: number) => sea.at(x, 353)
  path(samples(56, u => sample(-460 + 350 * u)), gold, 0.96, 1.55)
  for (let i = 0; i <= 5; i++) dot(sample(-397 + 50 * i), 2.6, gold, 1 - i / 7)
  dashed([sample(-397), [6, 861], [165, 861]], 0.8, gold)
  label([6, 888], 'h(t) = ' + sea.wave(-397, 353).toFixed(2), gold)
}
