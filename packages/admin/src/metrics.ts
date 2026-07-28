// Pure sampling arithmetic for the live metrics. Like host.ts, no `node:`
// import may ever appear in this file: page.tsx imports sparkPath and the Live
// type, so this module rides into the client graph. The sampler loop that
// actually reads /proc lives in handler.ts, which the kit guard plugin blocks.
//
// The design follows what every serious monitor does and nothing more: read
// cumulative kernel counters, derive rates from the delta between two samples,
// keep a small fixed ring in memory, and let absence stay absence — a missed
// sample is a `null` slot and renders as a gap, never as a zero.

/** What the loader ships to the screen: three rings and their cadence. */
export type Live = {
	/** Seconds between samples. The chart caption derives from this, so it cannot lie. */
	step: number
	/** Ring capacity in slots. Series are right-aligned against it as they fill. */
	span: number
	/** CPU busy percent across all vCPUs, 0–100, one decimal. */
	cpu: (number | null)[]
	/** `MemAvailable` in kB, as the kernel reports it. */
	mem: (number | null)[]
	/** The 1-minute load average. */
	load: (number | null)[]
}

/** The two counters CPU busy derives from, in USER_HZ ticks. */
export type CpuSample = { idle: number; total: number }

/**
 * The aggregate `cpu` line of /proc/stat. Idle time is idle plus iowait;
 * the total stops after steal because guest and guest_nice are already
 * counted inside user and nice.
 */
export const parseCpuStat = (text: string): CpuSample | undefined => {
	const line = text.split('\n')[0] ?? ''
	if (!/^cpu\s/.test(line)) return undefined
	const fields = line.trim().split(/\s+/).slice(1, 9).map(Number)
	if (fields.length < 5 || fields.some(value => !Number.isFinite(value) || value < 0)) return undefined
	let total = 0
	for (const value of fields) total += value
	return { idle: fields[3] + fields[4], total }
}

/**
 * Busy percent between two samples, one decimal. `undefined` whenever the
 * counters cannot support the claim — no elapsed ticks, or a counter that
 * went backwards, which must surface as absence and never as a spike.
 */
export const cpuBusy = (prev: CpuSample, next: CpuSample): number | undefined => {
	const total = next.total - prev.total
	const idle = next.idle - prev.idle
	if (total <= 0 || idle < 0 || idle > total) return undefined
	return Math.round((1 - idle / total) * 1000) / 10
}

/** A fixed-capacity ring: push appends, the oldest slot falls off the left. */
export type Ring = { push: (value: number | null) => void; values: () => (number | null)[] }

export const ring = (capacity: number): Ring => {
	const slots: (number | null)[] = []
	return {
		push(value) {
			slots.push(value)
			if (slots.length > capacity) slots.shift()
		},
		values: () => slots.slice(),
	}
}

/**
 * One ring as an SVG path in a `0 0 span-1 height` viewBox, right-aligned so
 * the newest sample sits at the right edge and the line crawls left as the
 * ring fills. A `null` — or anything non-finite, which is not a measurement —
 * breaks the path: missing data renders as a gap, never as a line drawn
 * across it. A point with no neighbour closes onto itself, which a round
 * linecap paints as a dot, so intermittent readings degrade to a dotted line
 * instead of vanishing. Values are clamped into the domain so an outlier
 * cannot escape the viewBox. Returns '' only when there is nothing measured
 * to draw at all, or the domain has no extent.
 */
export const sparkPath = (
	values: (number | null)[],
	domain: [number, number],
	span: number,
	height: number,
): string => {
	const [low, high] = domain
	if (high <= low) return ''
	const window = values.length > span ? values.slice(-span) : values
	const offset = span - window.length
	let path = ''
	let run = 0
	let last = ''
	for (let i = 0; i < window.length; i++) {
		const value = window[i]
		if (value === null || !Number.isFinite(value)) {
			if (run === 1) path += `L${last}`
			run = 0
			continue
		}
		const clamped = Math.min(high, Math.max(low, value))
		const y = Math.round((1 - (clamped - low) / (high - low)) * height * 10) / 10
		last = `${offset + i} ${y}`
		path += `${run === 0 ? 'M' : 'L'}${last}`
		run++
	}
	if (run === 1) path += `L${last}`
	return path
}
