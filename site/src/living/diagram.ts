import type { Point } from './stage'

export type Sheet = { canvas: HTMLCanvasElement; cut: number; pointer: number }
export type Diagram = (sheet: Sheet, time: number, amount: number, day: boolean) => void

export const tau = 2 * Math.PI
export const samples = <T>(count: number, at: (u: number) => T) => Array.from({ length: count + 1 }, (_, i) => at(i / count))

/** Art coordinates are on the z = 0 plane. A positive z comes out of the drawing. */
function camera(yaw: number, pitch: number, center: number) {
  const c = Math.cos(yaw), s = Math.sin(yaw), a = Math.cos(pitch), b = Math.sin(pitch)
  return (x: number, y: number, z = 0): Point => {
    const side = c * (x - 440) + s * z
    const depth = c * z - s * (x - 440)
    const k = 1800 / (1800 - a * depth + b * (y - center))
    return [440 + side * k, center + (a * (y - center) + b * depth) * k]
  }
}

/** One sheet extends 200 art pixels to either side of the painting and 100 above and below. */
export function sheet({ canvas, cut, pointer }: Sheet, height: number, day: boolean, time: number, horizon = height / 2) {
  const ctx = canvas.getContext('2d')
  if (!ctx || !canvas.clientWidth) return
  const ratio = Math.min(Math.max(1.5, devicePixelRatio), 2)
  const width = Math.round(canvas.clientWidth * ratio), rows = Math.round(canvas.clientHeight * ratio)
  if (canvas.width !== width || canvas.height !== rows) { canvas.width = width; canvas.height = rows }
  const scale = width / 1280
  ctx.setTransform(scale, 0, 0, rows / (height + 200), 200 * scale, 100 * rows / (height + 200))
  ctx.clearRect(-200, -100, 1280, height + 200)
  ctx.lineJoin = 'round'
  ctx.lineCap = 'round'

  const ink = day ? '#234776' : '#b1d6ff'
  const gold = day ? '#805321' : '#ffda94'
  const paper = day ? '#e7edf4' : '#12243e'
  const accent = day ? '#3577b3' : '#7cc8ff'
  const edge = cut * 880
  const unit = Math.min(3.6, ratio / scale)

  const path = (points: Point[], color = ink, opacity = 0.65, weight = 1, fill?: string) => {
    ctx.beginPath()
    for (const [x, y] of points) ctx.lineTo(x, y)
    if (fill) {
      ctx.closePath()
      ctx.globalAlpha = 1
      ctx.fillStyle = fill
      ctx.fill()
    }
    ctx.globalAlpha = opacity
    ctx.lineWidth = weight * Math.sqrt(unit)
    ctx.strokeStyle = color
    ctx.stroke()
  }

  const dot = ([x, y]: Point, size = 3, color = gold, opacity = 1) => {
    ctx.beginPath()
    ctx.arc(x, y, size * Math.sqrt(unit), 0, tau)
    ctx.globalAlpha = opacity
    ctx.fillStyle = color
    ctx.fill()
  }

  const label = ([x, y]: Point, text: string, color = ink, align: CanvasTextAlign = 'left', opacity = 1) => {
    ctx.font = `450 ${Math.max(21, 11 * unit)}px "JetBrains Mono Variable", monospace`
    ctx.textAlign = align
    ctx.textBaseline = 'middle'
    ctx.fillStyle = color
    ctx.globalAlpha = opacity
    ctx.fillText(text, x, y)
  }

  const dashed = (points: Point[], opacity = 0.45, color = ink) => {
    ctx.setLineDash([5, 9])
    path(points, color, opacity)
    ctx.setLineDash([])
  }

  // Sample the same motion as the current frame, backwards in scene time.
  const trail = (at: (age: number) => Point, seconds: number) => {
    let previous = at(0)
    for (let i = 1; i <= 24; i++) {
      const point = at(seconds * i / 24)
      const alpha = 1 - i / 25
      path([point, previous], gold, alpha, 2)
      if (i % 6 === 0) dot(point, 3, gold, alpha)
      previous = point
    }
  }

  const clip = (draw: () => void) => {
    ctx.save()
    ctx.beginPath()
    ctx.rect(-200, -100, edge + 200 + 200 * Math.max(0, 5 * cut - 4), height + 200)
    ctx.clip()
    draw()
    ctx.restore()
  }

  const seam = () => {
    if (cut >= 1) return
    const shine = ctx.createLinearGradient(0, -68, 0, height + 74)
    shine.addColorStop(0, 'transparent')
    shine.addColorStop(0.2, gold)
    shine.addColorStop(0.8, gold)
    shine.addColorStop(1, 'transparent')
    ctx.globalAlpha = 0.86 * Math.min(1, (1 - cut) * 15)
    ctx.fillStyle = shine
    ctx.fillRect(edge - 1, -68, 2, height + 142)
    for (const y of [-24, height + 30]) {
      path([[edge - 9, y], [edge + 9, y]], gold, 0.95, 1.3)
      dot([edge, y], 2)
    }
  }

  // Hold the model in register at the cut. The camera orbits as the last of the paint falls away.
  const t = Math.max(0, (cut - 0.57) / 0.43)
  const open = t * t * (3 - 2 * t)
  const yaw = (-0.8 + 0.14 * Math.sin(tau * time / 16) + 0.31 * pointer) * open
  const project = camera(yaw, -0.025 * open, horizon)
  return { ctx, ink, paper, gold, accent, path, dashed, dot, label, trail, clip, project, seam }
}

export type Pen = NonNullable<ReturnType<typeof sheet>>
