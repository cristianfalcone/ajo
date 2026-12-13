import { fragment, vertex } from './shader'

export type Point = [number, number]
export type Rect = [x: number, y: number, width: number, height: number]

/**
 * A pose: the part turns by `angle` about `pivot` (in the plane of an ellipse
 * with `radii` tilted by `tilt`, for a wheel seen at an angle), is scaled, then
 * moves by `offset`.
 */
export type Pose = { pivot: Point; offset: Point; angle: number; scale?: Point; plane?: { radii: Point; tilt: number } }

/**
 * Where things are, for motions that aim at them. Scene units are art pixels
 * for a single painting, and CSS pixels of the canvas for a composition.
 */
export type Space = {
  size: Point
  /** A point of an asset's painting, given in its art pixels, in scene units. */
  at: (asset: string, point: Point) => Point
  /** Scene units per art pixel of an asset. */
  scale: (asset: string) => number
  /** A rectangle of an asset's painting, given in its art pixels, in scene units. */
  rect: (asset: string, rect: Rect) => Rect
  /** What the art pipeline wrote about an asset: its size, its layers' rectangles and a strip's frames and anchors. */
  layout: (asset: string) => Layout
}

/** A time function; `amount` is 0 at rest and 1 when fully alive. Results are in scene units. */
type Motion<T> = (time: number, amount: number, space: Space) => T

/**
 * One painted layer and how it moves. Fixed coordinates and lengths are in the
 * art pixels of its asset, so they follow the painting wherever it is placed.
 */
export type Layer = {
  /** The asset (a folder in /art) the layer belongs to; defaults to the scene's own. */
  asset?: string
  /** Painted layer and optional field, both in the asset's folder. */
  image: string
  field?: string
  pose?: Motion<Pose>
  opacity?: Motion<number>
  /** Displacement of the point a string is tied to; field.r says how much of it each pixel takes. */
  follow?: Motion<Point>
  /** A hanging part (field.r runs from its root, 0, to its free end, 1). */
  swing?: { pivot: Point; angle: Motion<number> }
  flutter?: { amplitude: number; wavelengths: number; cycles: number; growth: number; axis: Point }
  /** Grass or anything rooted in field.r; gusts travel across the scene at `speed` scene units per second. */
  sway?: { amplitude: number; speed: number; flicker: number; cycles: number; axis: Point }
  /** Water in field.g climbing the shore along `axis`. */
  swash?: { reach: number; cycles: number; rise: number; ripple: number; axis: Point }
  /** Sparkle strength for reflections in field.b. */
  glint?: number
  /** Lamps in field.a: a flame (sharpness 0) wavers, a status light (1) blinks; with a `pulse`, lights ripple outward from it. */
  light?: { strength: number; cycles: number; sharpness: number; pulse?: { center: Point; wavelength: number } }
  /** Extra brightness for the lamps in field.a, in step with something else (a turning beam). */
  glow?: Motion<number>
  /** A band of light that sweeps over the metal in field.a along `axis`. */
  sheen?: { strength: number; cycles: number; width: number; axis: Point }
  /** Water in field.g swaying sideways, which bends the reflections in it. */
  wobble?: { amplitude: number; wavelength: number; cycles: number }
  /** A strip of equal frames (the layout says how many); `frame` picks one. */
  sprite?: { frame: Motion<number> }
  twinkle?: { stars: [x: number, y: number, radius: number, phase: number][]; size: number; cycles: number }
  /**
   * A string drawn by the shader from `from` (near the viewer) to `to`, sagging
   * under its own weight; width and blur go from their near to their far value.
   */
  thread?: { from: Motion<Point>; to: Motion<Point>; sag: number; width: Point; blur: Point; color: [number, number, number] }
  /** A lighthouse beam drawn by the shader: `turn` is the lamp's angle (0 facing the viewer). */
  beam?: { origin: Point; reach: number; spread: number; glare: number; turn: Motion<number> }
}

/**
 * A single painting (no layer names an asset) is drawn in its own art pixels;
 * a composition in the CSS pixels of its canvas.
 */
export type Scene = {
  /**
   * Seconds per cycle for every rate in the scene. A closed loop completes whole
   * cycles in it; an endless scene uses 1, so its rates are in cycles per second.
   */
  period: number
  /** Where time wraps: the period for a loop, Infinity for a scene that never repeats. */
  span?: number
  /** Wind harmonics shared by every part of the scene: [amplitude, cycles per period, phase]. */
  wind: [number, number, number][]
  layers: Layer[]
  /** Assets that look the same by day and by night, so they have no day version. */
  constant?: string[]
}

/** The angle of a motion that makes `cycles` whole cycles per period, at a moment. */
export const cycle = (period: number) => (cycles: number, time: number, phase = 0) => 2 * Math.PI * cycles * time / period + phase

/** The scene's wind as a function of time: the same sum of harmonics the shader evaluates. */
export const breeze = (wind: Scene['wind'], period: number) => {
  const angle = cycle(period)
  return (time: number) => wind.reduce((sum, [amplitude, cycles, phase]) => sum + amplitude * Math.sin(angle(cycles, time, phase)), 0)
}

/** A point on a cubic Bézier curve. */
export const bezier = ([a, b, c, d]: Point[], t: number): Point => {
  const u = 1 - t
  return [0, 1].map(i => u * u * u * a[i] + 3 * u * u * t * b[i] + 3 * u * t * t * c[i] + t * t * t * d[i]) as Point
}

type Matrix = [number, number, number, number]  // column-major 2 × 2: a b (first column), c d

const multiply = ([a, b, c, d]: Matrix, [e, f, g, h]: Matrix): Matrix => [a * e + c * f, b * e + d * f, a * g + c * h, b * g + d * h]
const rotation = (angle: number): Matrix => [Math.cos(angle), Math.sin(angle), -Math.sin(angle), Math.cos(angle)]
const invert = ([a, b, c, d]: Matrix): Matrix => { const det = a * d - b * c; return [d / det, -b / det, -c / det, a / det] }

/** The linear part of a pose, from painted offsets to moved offsets. */
const linear = ({ angle, scale = [1, 1], plane }: Pose): Matrix => {
  let turn = rotation(angle)
  if (plane) {
    const frame = multiply(rotation(plane.tilt), [plane.radii[0], 0, 0, plane.radii[1]])
    turn = multiply(multiply(frame, turn), invert(frame))
  }
  return multiply([scale[0], 0, 0, scale[1]], turn)
}

/** Where a point goes under a pose. */
export const place = (pose: Pose, [x, y]: Point): Point => {
  const [a, b, c, d] = linear(pose), dx = x - pose.pivot[0], dy = y - pose.pivot[1]
  return [pose.pivot[0] + pose.offset[0] + a * dx + c * dy, pose.pivot[1] + pose.offset[1] + b * dx + d * dy]
}

/** How far a point goes under a pose. */
export const moved = (pose: Pose, point: Point): Point => {
  const [x, y] = place(pose, point)
  return [x - point[0], y - point[1]]
}

/** Left, top, right and bottom edges. */
export type Bounds = [number, number, number, number]

/**
 * Where a layer can paint at a moment, in scene units: its rectangles (both
 * versions) grown by the farthest its paint is carried (a string's pull, a
 * hanging part's flutter and swing, a star's twinkle), then posed. Sway,
 * wobble and swash move paint only where the field lies at the destination,
 * so they stay inside the rectangles.
 */
export function extent(layer: Layer, asset: string, rects: Rect[], time: number, amount: number, space: Space): Bounds {
  const k = space.scale(asset)
  let [left, top, right, bottom] = [Infinity, Infinity, -Infinity, -Infinity]
  for (const [x, y, w, h] of rects) [left, top, right, bottom] = [Math.min(left, x), Math.min(top, y), Math.max(right, x + w), Math.max(bottom, y + h)]
  let reach = Math.hypot(...layer.follow?.(time, amount, space) ?? [0, 0])
  if (layer.swing) {
    // two passes of a flutter wave up to 1.35 amplitudes each, then the turn about the root
    const flutter = 2.7 * (layer.flutter?.amplitude ?? 0) * k * amount
    const [px, py] = space.at(asset, layer.swing.pivot)
    const arm = Math.hypot(Math.max(px - left, right - px), Math.max(py - top, bottom - py)) + flutter
    reach += flutter + Math.abs(layer.swing.angle(time, amount, space)) * arm
  }
  if (layer.twinkle) {
    const size = layer.twinkle.size * amount
    reach += Math.max(...layer.twinkle.stars.map(([, , radius]) => radius)) * k * size / (1 - size)
  }
  [left, top, right, bottom] = [left - reach, top - reach, right + reach, bottom + reach]
  const pose = layer.pose?.(time, amount, space)
  if (!pose) return [left, top, right, bottom]
  const corners = ([[left, top], [right, top], [left, bottom], [right, bottom]] as Point[]).map(corner => place(pose, corner))
  const [xs, ys] = [corners.map(([x]) => x), corners.map(([, y]) => y)]
  return [Math.min(...xs), Math.min(...ys), Math.max(...xs), Math.max(...ys)]
}

// Scratch space for uniforms, filled anew for every layer.
const matrix = new Float32Array(9)
const stars = new Float32Array(16)
const points = new Float32Array(24 * 4)

/** Column-major 3 × 3 inverse of a pose, mapping destination pixels back to their source. */
const inverse = (pose: Pose) => {
  const [a, b, c, d] = invert(linear(pose))
  const [px, py] = [pose.pivot[0] + pose.offset[0], pose.pivot[1] + pose.offset[1]]
  matrix.set([a, b, 0, c, d, 0, pose.pivot[0] - (a * px + c * py), pose.pivot[1] - (b * px + d * py), 1])
  return matrix
}

const identity = new Float32Array([1, 0, 0, 0, 1, 0, 0, 0, 1])

/** Loads an image as a mipmapped texture. Fields are measurements: not premultiplied, not color managed. */
async function texture(gl: WebGL2RenderingContext, url: string, data: boolean) {
  const image = new Image()
  image.src = url
  await image.decode()
  const handle = gl.createTexture()!
  gl.bindTexture(gl.TEXTURE_2D, handle)
  gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL, !data)
  gl.pixelStorei(gl.UNPACK_COLORSPACE_CONVERSION_WEBGL, data ? gl.NONE : gl.BROWSER_DEFAULT_WEBGL)
  gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, image)
  gl.generateMipmap(gl.TEXTURE_2D)
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR_MIPMAP_LINEAR)
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR)
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE)
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE)
  return handle
}

function compile(gl: WebGL2RenderingContext) {
  const program = gl.createProgram()!
  for (const [type, source] of [[gl.VERTEX_SHADER, vertex], [gl.FRAGMENT_SHADER, fragment]] as const) {
    const shader = gl.createShader(type)!
    gl.shaderSource(shader, source)
    gl.compileShader(shader)
    if (!gl.getShaderParameter(shader, gl.COMPILE_STATUS)) throw new Error(gl.getShaderInfoLog(shader) ?? 'shader')
    gl.attachShader(program, shader)
  }
  gl.linkProgram(program)
  if (!gl.getProgramParameter(program, gl.LINK_STATUS)) throw new Error(gl.getProgramInfoLog(program) ?? 'program')
  return program
}

export type Layout = {
  size: Point
  layers: Record<string, Rect>
  /** Frames in each sprite strip. */
  frames?: Record<string, number>
  /** A strip's anchors, in its pixels: the eye every frame is aligned by, and where the feet rest relative to it. */
  eye?: Point
  feet?: Point
}

/** Every painting has a night and a day version, cut alike; a stage cross-fades between them. */
export type Variant = 'night' | 'day'

type Options = {
  /** The asset of layers that name none. */
  asset: string
  /** Where an asset's poster is, in CSS pixels relative to the canvas; null when it is not on the page. */
  locate: (asset: string) => Rect | null
  /** The version to show first. */
  variant: Variant
}

/** A drawn scene: `mix` goes from 0 (night) to 1 (day), and `load` prepares a version before it is shown. */
export type Stage = { draw: (time: number, amount: number) => void; mix: number; load: (variant: Variant) => Promise<void> }

/** Prepares a scene on a canvas; resolves to its stage, or null without WebGL2. */
export async function stage(canvas: HTMLCanvasElement, scene: Scene, { asset: main, locate, variant }: Options, signal: AbortSignal): Promise<Stage | null> {
  const gl = canvas.getContext('webgl2', { alpha: true, premultipliedAlpha: true, antialias: false, powerPreference: 'low-power' })
  if (!gl) return null
  signal.addEventListener('abort', () => gl.getExtension('WEBGL_lose_context')?.loseContext(), { once: true })

  const program = compile(gl)
  const cache = new Map<string, WebGLUniformLocation | null>()
  const at = (name: string) => cache.get(name) ?? cache.set(name, gl.getUniformLocation(program, name)).get(name)!

  gl.bindVertexArray(gl.createVertexArray())
  gl.bindBuffer(gl.ARRAY_BUFFER, gl.createBuffer())
  gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1, -1, 1, -1, -1, 1, 1, 1]), gl.STATIC_DRAW)
  const corner = gl.getAttribLocation(program, 'a_corner')
  gl.enableVertexAttribArray(corner)
  gl.vertexAttribPointer(corner, 2, gl.FLOAT, false, 0, 0)

  const empty = gl.createTexture()
  gl.bindTexture(gl.TEXTURE_2D, empty)
  gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, 1, 1, 0, gl.RGBA, gl.UNSIGNED_BYTE, new Uint8Array(4))

  const assetOf = (layer: Layer) => layer.asset ?? main
  const assets = [...new Set(scene.layers.map(assetOf))]
  /** Where a version of an asset is published: `<asset>-day` by day, unless the asset is the same at any hour. */
  const folder = (asset: string, variant: Variant) => variant === 'day' && !scene.constant?.includes(asset) ? `${asset}-day` : asset

  type Version = { layouts: Map<string, Layout>; textures: { image: WebGLTexture | null; field: WebGLTexture | null }[] }
  const versions: Partial<Record<Variant, Version>> = {}
  const loading: Partial<Record<Variant, Promise<void>>> = {}
  const load = (variant: Variant) => loading[variant] ??= (async () => {
    const layouts = new Map<string, Layout>()
    await Promise.all(assets.map(async name => layouts.set(name, await (await fetch(`/art/${folder(name, variant)}/layout.json`, { signal })).json())))
    const textures = await Promise.all(scene.layers.map(async layer => ({
      image: layer.beam || layer.thread ? empty : await texture(gl, `/art/${folder(assetOf(layer), variant)}/${layer.image}.webp`, false),
      field: layer.field ? await texture(gl, `/art/${folder(assetOf(layer), variant)}/${layer.field}.webp`, true) : empty,
    })))
    versions[variant] = { layouts, textures }
  })()

  await load(variant)
  if (signal.aborted) return null

  gl.useProgram(program)
  gl.enable(gl.BLEND)
  gl.enable(gl.SCISSOR_TEST)
  gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA)
  gl.uniform1i(at('u_image'), 0)
  gl.uniform1i(at('u_field'), 1)
  gl.uniform1i(at('u_dayImage'), 2)
  gl.uniform1i(at('u_dayField'), 3)
  gl.uniform1f(at('u_period'), scene.period)
  const wind = new Float32Array(16)
  scene.wind.forEach(([amplitude, cycles, phase], i) => wind.set([amplitude, cycles, phase, 0], i * 4))
  gl.uniform4fv(at('u_wind'), wind)

  const composed = scene.layers.some(layer => layer.asset)
  /** Where every asset is this frame, in scene units. Both versions share the painting's frame. */
  const measure = (): Space => {
    const layouts = (versions.night ?? versions.day)!.layouts
    const size: Point = composed ? [canvas.clientWidth, canvas.clientHeight] : layouts.get(main)!.size
    const units = size[0] / (canvas.clientWidth || 1)
    const boxes = new Map<string, Rect>()
    // an asset that is not on the page (a bird that only exists in motion) has one scene unit per pixel
    for (const [name, layout] of layouts) {
      const found = locate(name)
      boxes.set(name, found ? found.map(value => value * units) as Rect : [0, 0, ...layout.size])
    }
    const rect = (name: string, [x, y, w, h]: Rect): Rect => {
      const [bx, by, bw, bh] = boxes.get(name)!, [lw, lh] = layouts.get(name)!.size
      return [bx + x * bw / lw, by + y * bh / lh, w * bw / lw, h * bh / lh]
    }
    return {
      size,
      rect,
      at: (name, [x, y]) => rect(name, [x, y, 0, 0]).slice(0, 2) as Point,
      scale: name => boxes.get(name)![2] / layouts.get(name)!.size[0],
      layout: name => layouts.get(name)!,
    }
  }

  const view: Stage = {
    mix: variant === 'day' ? 1 : 0,
    load,
    /** Draws the scene at a moment of its time, between night and day by `mix`. */
    draw(time: number, amount: number) {
      const ratio = Math.min(Math.max(devicePixelRatio, composed ? 1 : 1.5), 2)
      const width = Math.round(canvas.clientWidth * ratio), height = Math.round(canvas.clientHeight * ratio)
      if (!width || !height) return
      if (canvas.width !== width || canvas.height !== height) { canvas.width = width; canvas.height = height }
      gl.viewport(0, 0, width, height)
      gl.scissor(0, 0, width, height)
      gl.clearColor(0, 0, 0, 0)
      gl.clear(gl.COLOR_BUFFER_BIT)
      const space = measure()
      /** Shades only the device pixels within bounds in scene units; false when none of them is on the canvas. */
      const clip = ([left, top, right, bottom]: Bounds) => {
        const [sx, sy] = [width / space.size[0], height / space.size[1]]
        const [x0, x1] = [Math.max(0, Math.floor(left * sx)), Math.min(width, Math.ceil(right * sx))]
        const [y0, y1] = [Math.max(0, Math.floor(top * sy)), Math.min(height, Math.ceil(bottom * sy))]
        if (x1 <= x0 || y1 <= y0) return false
        gl.scissor(x0, height - y1, x1 - x0, y1 - y0)
        return true
      }
      gl.uniform2fv(at('u_size'), space.size)
      gl.uniform2f(at('u_resolution'), width, height)
      gl.uniform1f(at('u_time'), time)
      gl.uniform1f(at('u_amount'), amount)

      scene.layers.forEach((layer, index) => {
        const asset = assetOf(layer), k = space.scale(asset)
        const point = (p: Point) => space.at(asset, p)

        gl.uniformMatrix3fv(at('u_pose'), false, layer.pose ? inverse(layer.pose(time, amount, space)) : identity)
        gl.uniform2fv(at('u_follow'), layer.follow?.(time, amount, space) ?? [0, 0])
        const swing = layer.swing
        gl.uniform4f(at('u_swing'), ...(swing ? point(swing.pivot) : [0, 0] as Point), swing?.angle(time, amount, space) ?? 0, swing ? 1 : 0)
        const flutter = layer.flutter
        gl.uniform4f(at('u_flutter'), (flutter?.amplitude ?? 0) * k, flutter?.wavelengths ?? 0, flutter?.cycles ?? 0, flutter?.growth ?? 1)
        gl.uniform2fv(at('u_flutterAxis'), flutter?.axis ?? [0, 0])
        const sway = layer.sway
        // gusts cross the whole scene at one speed, whatever the size of the painting they bend
        gl.uniform4f(at('u_sway'), (sway?.amplitude ?? 0) * k, sway?.speed ?? 1, (sway?.flicker ?? 0) * k, sway?.cycles ?? 0)
        gl.uniform2fv(at('u_swayAxis'), sway?.axis ?? [0, 0])
        const swash = layer.swash
        gl.uniform4f(at('u_swash'), (swash?.reach ?? 0) * k, swash?.cycles ?? 1, swash?.rise ?? 0.5, (swash?.ripple ?? 0) * k)
        gl.uniform2fv(at('u_swashAxis'), swash?.axis ?? [0, 0])
        gl.uniform1f(at('u_glint'), layer.glint ?? 0)
        const pulse = layer.light?.pulse
        gl.uniform3f(at('u_pulse'), ...(pulse ? point(pulse.center) : [0, 0] as Point), (pulse?.wavelength ?? 0) * k)
        gl.uniform3f(at('u_wobble'), (layer.wobble?.amplitude ?? 0) * k, (layer.wobble?.wavelength ?? 1) * k, layer.wobble?.cycles ?? 0)
        gl.uniform2f(at('u_frames'), space.layout(asset).frames?.[layer.image] ?? 1, layer.sprite?.frame(time, amount, space) ?? 0)
        gl.uniform4f(at('u_sheen'), layer.sheen?.strength ?? 0, layer.sheen?.cycles ?? 0, (layer.sheen?.width ?? 1) * k, 0)
        gl.uniform2fv(at('u_sheenAxis'), layer.sheen?.axis ?? [1, 0])
        const opacity = layer.opacity?.(time, amount, space) ?? 1
        stars.fill(0)
        layer.twinkle?.stars.forEach(([sx, sy, radius, phase], i) => stars.set([...point([sx, sy]), radius * k, phase], i * 4))
        gl.uniform4fv(at('u_stars'), stars)
        gl.uniform2f(at('u_twinkle'), layer.twinkle?.size ?? 0, layer.twinkle?.cycles ?? 0)
        const thread = layer.thread
        if (thread) {
          const [a, b] = [thread.from(time, amount, space), thread.to(time, amount, space)]
          const length = Math.hypot(b[0] - a[0], b[1] - a[1])
          const box: Bounds = [Infinity, Infinity, -Infinity, -Infinity]
          for (let i = 0; i < 24; i++) {
            const t = i / 23, near = (1 - t) ** 2
            // it bows away from the line, toward the ground, most in the middle (a catenary is close to a parabola)
            const bow = thread.sag * length * 4 * t * (1 - t), side = (b[0] - a[0]) * (b[1] - a[1]) < 0 ? 1 : -1
            const x = a[0] + (b[0] - a[0]) * t + side * (b[1] - a[1]) / length * -bow
            const y = a[1] + (b[1] - a[1]) * t + side * (b[0] - a[0]) / length * bow
            const width = thread.width[1] + (thread.width[0] - thread.width[1]) * near
            const blur = thread.blur[1] + (thread.blur[0] - thread.blur[1]) * near
            points.set([x, y, width, blur], i * 4)
            const reach = width + blur + 2
            box[0] = Math.min(box[0], x - reach); box[1] = Math.min(box[1], y - reach)
            box[2] = Math.max(box[2], x + reach); box[3] = Math.max(box[3], y + reach)
          }
          gl.uniform4fv(at('u_thread'), points)
          gl.uniform1i(at('u_threadCount'), 24)
          gl.uniform3fv(at('u_threadColor'), thread.color)
          // a string is the same at any hour
          gl.uniform4f(at('u_beam'), 0, 0, 0, 0)
          gl.uniform1f(at('u_opacity'), opacity)
          if (clip(box)) gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4)
          return
        }
        gl.uniform1i(at('u_threadCount'), 0)

        // one version stands in for the other until it has loaded (the mix is then 0 or 1 anyway)
        const night = versions.night ?? versions.day!, day = versions.day ?? versions.night!
        const bounds = (version: Version) => space.rect(asset, version.layouts.get(asset)!.layers[layer.image] ?? [0, 0, ...version.layouts.get(asset)!.size])
        const bind = (unit: number, texture: WebGLTexture | null) => { gl.activeTexture(gl.TEXTURE0 + unit); gl.bindTexture(gl.TEXTURE_2D, texture) }
        bind(0, night.textures[index].image)
        bind(1, night.textures[index].field)
        bind(2, day.textures[index].image)
        bind(3, day.textures[index].field)
        const rects = [bounds(night), bounds(day)]
        gl.uniform4fv(at('u_rect'), rects[0])
        gl.uniform4fv(at('u_dayRect'), rects[1])
        gl.uniform1f(at('u_mix'), view.mix)
        // lamps, glows and beams belong to the night, and go out as the day comes
        const dark = 1 - view.mix
        gl.uniform3f(at('u_light'), (layer.light?.strength ?? 0) * dark, layer.light?.cycles ?? 0, layer.light?.sharpness ?? 0)
        gl.uniform1f(at('u_glow'), (layer.glow?.(time, amount, space) ?? 0) * dark)
        const beam = layer.beam
        if (beam) {
          if (dark <= 0) return
          const turn = beam.turn(time, amount, space)
          gl.uniform4f(at('u_beam'), ...point(beam.origin), beam.reach * k, beam.spread)
          gl.uniform3f(at('u_beamTurn'), Math.sin(turn), Math.cos(turn), beam.glare * k * Math.sqrt(dark))
        } else gl.uniform4f(at('u_beam'), 0, 0, 0, 0)
        gl.uniform1f(at('u_opacity'), opacity * (beam ? dark : 1))
        // a beam lights the air across the whole scene
        if (clip(beam ? [0, 0, ...space.size] : extent(layer, asset, rects, time, amount, space))) gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4)
      })
    },
  }

  return view
}
