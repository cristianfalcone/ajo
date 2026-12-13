import { samples, tau, type Pen } from './diagram'

/** Cache the relief. Only the two traveling waves and the camera change between frames. */
export function surface(level: number, height: (x: number, z: number) => number) {
  const grid = samples(38, v => samples(70, u => {
    const x = (u - 0.5) * 1400, z = (v - 0.5) * 1040
    const h = height(x, z)
    return { x, z, h: h < 0.5 ? -Infinity : h }
  }))

  return ({ ctx, project, path, dot, ink, accent }: Pen, time: number) => {
    const wave = (x: number, z: number) => 9 * Math.sin(x * 0.024 - z * 0.015 - tau * time / 4)
      + 4 * Math.sin(x * 0.043 + z * 0.03 - tau * time / 2)
    const at = (x: number, z: number, h = -Infinity) => project(440 + x, level - Math.max(h, wave(x, z)), z)
    const row = (v: number) => grid[v].map(({ x, z, h }) => at(x, z, h))
    let back = row(0)
    for (let v = 1; v < grid.length; v++) {
      const front = row(v)
      const strength = Math.sin(Math.PI * v / (grid.length - 1)) ** 0.65
      // Nearer ridges hide the grid behind them, even when the camera is oblique.
      if (grid[v].some(pt => pt.h > 0)) {
        ctx.globalCompositeOperation = 'destination-out'
        path([...front, [front.at(-1)![0], 1200], [front[0][0], 1200]], ink, 0, 1, ink)
        ctx.globalCompositeOperation = 'source-over'
      }
      ctx.beginPath()
      for (let i = 0; i < front.length; i++) {
        ctx.moveTo(...back[i])
        ctx.lineTo(...front[i])
      }
      ctx.globalAlpha = strength * 0.49
      ctx.strokeStyle = accent
      ctx.stroke()
      path(front, ink, strength * 0.57, 0.95)
      if (v % 4 === 1) {
        for (let i = 3; i < front.length; i += 5) dot(front[i], 1.7, ink, strength * 0.87)
      }
      back = front
    }
    return { at, wave }
  }
}
