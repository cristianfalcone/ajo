import type { Point, Space } from './stage'

/** A place a gull can land: a point of an asset where its feet rest, and the height of a frame there, in the asset's art pixels. */
export type Perch = { asset: string; point: Point; height: number }

/** Frames of the gull strip. */
const glide = 0, flap = [1, 2, 3, 4], flare = 5, touch = 6, sit = 7

type Where = { perch: Perch } | { side: -1 | 1; height: number; scale: number }

type Leg =
  | { kind: 'away'; start: number; end: number }
  | { kind: 'rest'; start: number; end: number; perch: Perch; facing: -1 | 1; turn?: number }
  | { kind: 'fly'; start: number; end: number; from: Where; to: Where; lift: number; bend: number }

/** Where the gull's eye is (every frame of the strip is aligned by it), the height of its frame, direction and frame. */
export type Gull = { at: Point; height: number; facing: -1 | 1; pitch: number; frame: number; visible: boolean }

type Options = {
  seed?: number
  /** Cruising speed at scale 1, in widths of the scene per second. */
  speed?: number
  /** Height of a frame for a gull flying near the viewer, as a fraction of the scene's height. */
  size?: number
  /** The eye relative to the feet in the sitting frame, in frame heights (facing right). */
  eye: Point
}

/** A small, fast, seedable random number generator (mulberry32). */
const random = (seed: number) => () => {
  seed = (seed + 0x6d2b79f5) | 0
  let t = Math.imul(seed ^ (seed >>> 15), 1 | seed)
  t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t
  return ((t ^ (t >>> 14)) >>> 0) / 4294967296
}

const bezier = ([a, b, c, d]: Point[], t: number): Point => {
  const u = 1 - t
  return [0, 1].map(i => u * u * u * a[i] + 3 * u * u * t * b[i] + 3 * u * t * t * c[i] + t * t * t * d[i]) as Point
}

const smooth = (t: number) => t * t * (3 - 2 * t)

/**
 * A gull with a mind of its own. It comes in from either side, lands on one of
 * the perches, waits, then flies to another perch or out of the picture, and
 * comes back later. Its itinerary is drawn from a seed, lazily, so the same
 * moment always looks the same while nothing ever repeats; positions are
 * resolved against the current space, so a resized page keeps it on course.
 */
export function gull(perches: Perch[], { seed = Math.random() * 2 ** 32, speed = 0.19, size = 0.075, eye }: Options) {

  const next = random(seed)
  const between = (low: number, high: number) => low + (high - low) * next()
  const pick = <T,>(list: T[]) => list[Math.floor(next() * list.length)]
  const legs: Leg[] = [{ kind: 'away', start: -1, end: between(1.5, 4) }]

  /** Plans the leg after the last one; flight durations are set when a space is known. */
  const plan = (space: Space) => {
    const last = legs[legs.length - 1]
    const start = last.end
    const offscreen = (): Where => ({ side: next() < 0.65 ? -1 : 1, height: between(0.08, 0.42), scale: between(0.8, 1.15) })
    if (last.kind === 'away') {
      const from = offscreen()
      const to: Where = next() < 0.75 ? { perch: pick(perches) } : { ...offscreen(), side: (from as { side: -1 | 1 }).side === -1 ? 1 : -1 }
      legs.push(flight(space, start, from, to))
    } else if (last.kind === 'fly') {
      if ('perch' in last.to) {
        const facing = heading(space, last.from, last.to)
        const end = start + between(3, 11)
        legs.push({ kind: 'rest', start, end, perch: last.to.perch, facing, turn: next() < 0.35 ? between(start + 1, end - 1) : undefined })
      } else legs.push({ kind: 'away', start, end: start + between(4, 16) })
    } else {
      const others = perches.filter(perch => perch !== last.perch)
      const to: Where = next() < 0.5 && others.length ? { perch: pick(others) } : offscreen()
      legs.push(flight(space, start, { perch: last.perch }, to))
    }
  }

  const flight = (space: Space, start: number, from: Where, to: Where): Leg => {
    const facing = heading(space, from, to)
    const [a, b] = [position(space, from, facing), position(space, to, facing)]
    const distance = Math.hypot(b[0] - a[0], b[1] - a[1])
    const scale = (depth(space, from) + depth(space, to)) / 2 / (size * space.size[1])
    const pace = speed * space.size[0] * Math.sqrt(scale) * between(0.85, 1.15)
    return { kind: 'fly', start, end: start + Math.max(1.6, distance / pace), from, to, lift: between(0.05, 0.16), bend: between(-0.3, 0.3) }
  }

  /** Where the eye is at a place, in scene units: above a perch's point, or just beyond an edge. */
  const position = (space: Space, where: Where, facing: -1 | 1): Point => {
    const [width, height] = space.size
    if (!('perch' in where)) return [where.side < 0 ? -0.08 * width : 1.08 * width, where.height * height]
    const [x, y] = space.at(where.perch.asset, where.perch.point)
    const unit = depth(space, where)
    return [x + eye[0] * unit * facing, y + eye[1] * unit]
  }

  /** How tall a frame is at a place, in scene units: on a perch it follows its asset's size on the page. */
  const depth = (space: Space, where: Where) =>
    'perch' in where ? where.perch.height * space.scale(where.perch.asset) : where.scale * size * space.size[1]

  const heading = (space: Space, from: Where, to: Where): -1 | 1 => {
    const x = (where: Where) => 'perch' in where ? space.at(where.perch.asset, where.perch.point)[0] : where.side * 1e5
    return x(to) >= x(from) ? 1 : -1
  }

  /** The gull at a moment. `at` is where its feet (sitting) or its body (flying) are. */
  return (time: number, space: Space): Gull => {
    while (legs[legs.length - 1].end <= time) plan(space)
    const leg = legs.find(leg => time < leg.end && time >= leg.start) ?? legs[legs.length - 1]

    if (leg.kind === 'away') return { at: [-1e4, -1e4], height: 1, facing: 1, pitch: 0, frame: glide, visible: false }

    if (leg.kind === 'rest') {
      const facing = leg.turn !== undefined && time > leg.turn ? (-leg.facing as -1 | 1) : leg.facing
      // it settles with a small dip after landing, and shifts its weight now and then
      const since = time - leg.start
      const dip = Math.exp(-since * 5) * Math.sin(since * 16) * 0.05 + 0.012 * Math.sin(time * 1.3) ** 8
      const height = depth(space, { perch: leg.perch })
      const [x, y] = position(space, { perch: leg.perch }, facing)
      return { at: [x, y + dip * height], height, facing, pitch: 0, frame: sit, visible: true }
    }

    const heading0 = heading(space, leg.from, leg.to)
    const [a, d] = [position(space, leg.from, heading0), position(space, leg.to, heading0)]
    const span = leg.end - leg.start
    const u = (time - leg.start) / span
    const dx = d[0] - a[0]
    const lift = leg.lift * space.size[1]
    const path = [a, [a[0] + dx * 0.35, a[1] - lift + leg.bend * lift], [d[0] - dx * 0.3, d[1] - lift * 0.7], d] as Point[]
    const landing = 'perch' in leg.to
    // it leaves quickly and brakes into a landing
    const s = landing ? 1 - (1 - u) ** 2 : 'perch' in leg.from ? u * u * (1.6 - 0.6 * u) : u
    const at = bezier(path, s)
    const ahead = bezier(path, Math.min(1, s + 0.01))
    const velocity: Point = [ahead[0] - at[0], ahead[1] - at[1]]
    const facing = heading0
    const height = depth(space, leg.from) + (depth(space, leg.to) - depth(space, leg.from)) * smooth(u)
    const left = span - (time - leg.start), since = time - leg.start
    const climbing = velocity[1] < -0.2 * Math.abs(velocity[0])
    const frame = landing && left < 0.16 ? touch
      : landing && left < 0.55 ? flare
      : 'perch' in leg.from && since < 0.14 ? touch
      : since < span * 0.35 || climbing || Math.sin(time * 0.9 + leg.start) > 0.55 ? flap[Math.floor(time / 0.085) % 4]
      : glide
    const pitch = Math.max(-0.35, Math.min(0.35, Math.atan2(velocity[1], Math.abs(velocity[0]) + 1e-6)))
    return { at, height, facing, pitch, frame, visible: true }
  }
}
