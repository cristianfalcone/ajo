// Bounded metric history and SVG sparkline formatting.

/** What the loader ships to the screen: three rings and their cadence. */
export type Live = {
	/** Seconds between samples. The chart caption derives from this, so it cannot lie. */
	step: number
	/** Ring capacity in slots; a series never holds more. */
	span: number
	/** CPU busy percent across all vCPUs, 0–100, one decimal. */
	cpu: (number | null)[]
	/** `MemAvailable` in kB, as the kernel reports it. */
	mem: (number | null)[]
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
 * One ring as an SVG path in a `0 0 span-1 height` viewBox. The samples the
 * ring holds spread across the whole width, the window the caption names, so
 * a young ring draws a line and not a mark at the edge; a lone sample sits at
 * the right edge, where now is. A `null` — or anything non-finite, which is
 * not a measurement — breaks the path: missing data renders as a gap, never
 * as a line drawn across it. A point with no neighbour closes onto itself,
 * which a round linecap paints as a dot, so intermittent readings degrade to
 * a dotted line instead of vanishing. Values are clamped into the domain so
 * an outlier cannot escape the viewBox. Returns '' only when there is nothing
 * measured to draw at all, or the domain has no extent.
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
	const x = (i: number) => window.length > 1 ? Math.round(i * (span - 1) / (window.length - 1) * 10) / 10 : span - 1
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
		last = `${x(i)} ${y}`
		path += `${run === 0 ? 'M' : 'L'}${last}`
		run++
	}
	if (run === 1) path += `L${last}`
	return path
}
