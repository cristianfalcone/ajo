// Every filesystem and process read on this screen. The kit guard plugin blocks
// this module from the client graph, so reading /proc and the state mount here
// is safe by construction.
//
// This handler tracks the `host` topic. Two things drive the emits: the host's
// own writes — the state directories are watched server-side, so the moment
// first boot or the apps projection publishes a file, an atomic rename on the
// other side of the bind mount, the kit re-runs this loader and pushes over the
// EventSource every page load already opens — and the metrics sampler, which
// ticks every five seconds to feed the rings. It pushes only when the payload
// hash changed. Live, with zero client code.

import { readFileSync, watch } from 'node:fs'
import { hostname } from 'node:os'
import { dirname } from 'node:path'
import * as auth from 'ajo-kit-auth'
import type { Head, Request, Response } from 'ajo-kit'
import { Failure } from 'ajo-kit'
import { emit } from 'ajo-kit/server'
import { maxLength, object, optional, parse, pipe, string, trim } from 'ajo-kit/validate'
import * as ops from '../ops'
import { parseAppsState, type AppsRecord } from '../apps'
import {
	parseCpuCount,
	parseHostState,
	parseLoadavg,
	parseMeminfo,
	parseUptime,
	type Data,
	type HostRecord,
} from '../host'
import { cpuBusy, parseCpuStat, ring, type CpuSample, type Ring } from '../metrics'

const STATE = process.env.AJO_STATE_FILE ?? '/ajo/state/host.tsv'
const APPS = process.env.AJO_APPS_FILE ?? '/ajo/state/apps/apps.tsv'
const OPS = process.env.AJO_OPS_RESULT ?? '/ajo/state/ops/last.tsv'

// Each source is wrapped on its own. A source that fails yields undefined, which
// the screen renders as an em dash; it never throws the request, and it never
// degrades into a zero.
const read = (path: string) => {
	try { return readFileSync(path, 'utf8') }
	catch { return undefined }
}

const of = <T>(path: string, parse: (text: string) => T | undefined) => {
	const text = read(path)
	return text === undefined ? undefined : parse(text)
}

// Watch the DIRECTORIES, not the files: both projections publish by atomic
// rename, which replaces the inode a file watch would be pinned to. A directory
// watch survives every rewrite. The 100 ms debounce folds one publish's burst
// of events into one emit.
//
// Reliability is layered, not assumed: a watcher can fail to start (the mount
// absent in dev) or die silently (inotify exhaustion), so the sampler tick
// re-emits every five seconds regardless. The push rate is bounded by the
// debounce and the tick — not by the kit's hash gate, which this payload
// defeats on every read (uptime, rss and the rings all move). The host keeps
// its own net too: the projection cron rewrites apps.tsv every minute even
// when no event fired.
const DEBOUNCE_MS = 100
const TICK_MS = Number(process.env.AJO_TICK_MS ?? '') || 5_000
const SPAN = 360

// The singleton lives on globalThis so a dev reload finds the running
// sampler's rings instead of empty ones no interval feeds. But the closures
// below capture this evaluation's `emit`, and a dev reload that re-evaluates
// the kit's server graph gives later evaluations a NEW connection set — so
// the ticker calls emit through a channel that every evaluation rebinds,
// keeping the one running sampler pointed at the graph that has the clients.
type LiveState = {
	rings: { cpu: Ring; mem: Ring; load: Ring }
	channel: { emit: typeof emit }
}
const shared = globalThis as { __ajoAdminLive?: LiveState }

const live = shared.__ajoAdminLive ??= (() => {
	const channel = { emit }
	const rings = { cpu: ring(SPAN), mem: ring(SPAN), load: ring(SPAN) }

	let settle: ReturnType<typeof setTimeout> | undefined
	const poke = () => {
		if (settle) return
		settle = setTimeout(() => {
			settle = undefined
			channel.emit('host')
		}, DEBOUNCE_MS)
		settle.unref?.()
	}
	for (const dir of new Set([dirname(STATE), dirname(APPS), dirname(OPS)])) {
		try {
			const watcher = watch(dir, poke)
			watcher.on('error', () => { /* the sampler tick covers it */ })
			watcher.unref?.()
		} catch {
			// Directory absent (dev without the state mount): the tick still emits.
		}
	}

	// The sampler. CPU busy is the delta against the previous tick, so the
	// first sample lands as null — an em dash, never a fabricated zero. It
	// starts with the process, not with the first visitor, so the rings are
	// already deep when someone connects; on a dev box without /proc every
	// slot is null and the screen shows exactly that.
	let prev: CpuSample | undefined
	const sample = () => {
		const stat = of('/proc/stat', parseCpuStat)
		const memory = of('/proc/meminfo', parseMeminfo)
		const loadavg = of('/proc/loadavg', parseLoadavg)
		rings.cpu.push(prev && stat ? cpuBusy(prev, stat) ?? null : null)
		prev = stat
		rings.mem.push(memory ? memory.available : null)
		rings.load.push(loadavg ? Number(loadavg[0]) : null)
		channel.emit('host')
	}
	sample()
	const ticker = setInterval(sample, TICK_MS)
	ticker.unref?.()

	return { rings, channel }
})()

live.channel.emit = emit

/** The projection, or the reason there is none. Unreadable counts as missing. */
const state = (): HostRecord => {
	const text = read(STATE)
	return text === undefined ? { kind: 'missing' } : parseHostState(text)
}

/** Same contract for the apps projection: absent until its first write. */
const apps = (): AppsRecord => {
	const text = read(APPS)
	return text === undefined ? { kind: 'missing' } : parseAppsState(text)
}

export async function page(req: Request): Promise<Data> {
	req.track?.('host')
	const opsText = read(OPS)
	return {
		host: state(),
		apps: apps(),
		ops: opsText === undefined ? { kind: 'missing' } : ops.parseOpsResult(opsText),
		operable: ops.available(),
		self: {
			name: hostname(),
			uptime: process.uptime(),
			rss: process.memoryUsage.rss(),
		},
		memory: of('/proc/meminfo', parseMeminfo),
		load: of('/proc/loadavg', parseLoadavg),
		uptime: of('/proc/uptime', parseUptime),
		cpus: of('/proc/cpuinfo', parseCpuCount),
		live: {
			step: TICK_MS / 1000,
			span: SPAN,
			cpu: live.rings.cpu.values(),
			mem: live.rings.mem.values(),
			load: live.rings.load.values(),
		},
	}
}

export async function head(): Promise<Head> {
	const host = state()
	return { title: host.kind === 'ok' ? `Host · ${host.record.hostname}` : 'Host' }
}

/** What the shell needs on every screen of this group. */
export type Shell = {
	user?: { name: string; role?: string; abilities: string[] }
	path: string
	/** Changes on every server render, so the client can tell a fresh push
	 * from its own timer ticks. The payload already defeats the hash gate on
	 * every read; this adds no pushes that were not already happening. */
	beat: number
	step: number
}

export async function layout(req: Request): Promise<Shell> {
	// Every authenticated screen hangs off the live channel through this
	// track: the sampler's five-second emit reaches whatever route is open,
	// so the shell's beat keeps moving — and the freshness chip only says
	// stale when the stream itself stopped, never because a screen's own
	// topics happen to be quiet. Found on People, which went amber in 13
	// seconds while the stream was perfectly healthy with nothing to say.
	req.track?.('host')

	// The group wares already refused anonymous requests; this names who got
	// through. The role is worn openly in the topbar — Owner and Developer
	// see different trees, and a person should know which one they are on.
	// The session ware already merged roles and abilities into req.user, so
	// nothing here touches the database.
	const user = req.user as (typeof req.user & { roles?: string[]; abilities?: string[] }) | undefined

	return {
		user: user && {
			name: String(user.name || user.email),
			role: user.roles?.[0],
			abilities: user.abilities ?? [],
		},
		path: req.path,
		beat: Date.now(),
		step: TICK_MS / 1000,
	}
}

const Operate = object({
	verb: pipe(string(), trim(), maxLength(16)),
	app: pipe(string(), trim(), maxLength(32)),
	confirm: optional(pipe(string(), trim(), maxLength(32))),
})

export const actions = {

	// The typed write: one validated line into the FIFO the deploy mounted.
	// The client refuses what it can prove invalid; the host agent refuses
	// everything else. The result arrives as a projection push, not as this
	// response — the id is what correlates the two.
	operate: async (req: Request) => {
		auth.authorize(req, 'apps:operate')

		const input = parse(Operate, req.body)

		// remove is the first irreversible verb, so it alone demands the typed
		// name — enforced here, where no client rendering its own button can
		// skip it. The other verbs must not grow this friction.
		if (input.verb === 'remove' && input.confirm !== input.app) {
			throw new Failure(400, 'Type the App name to confirm removal')
		}

		try {
			return { id: ops.request(input.verb, input.app) }
		} catch (error) {
			const code = (error as { code?: string }).code
			const reason = error instanceof Error ? error.message : 'request failed'

			// ENXIO: the FIFO has no reader — the agent is down. That is a
			// host condition, not a caller mistake, and reads as one.
			if (code === 'ENXIO') throw new Failure(503, 'The host agent is not listening')
			if (reason === 'the operations capability is not mounted') throw new Failure(503, reason)
			throw new Failure(400, reason)
		}
	},

	signout: async (req: Request, res: Response) => {
		const session = auth.cookie.read(req)

		if (session) await auth.session.remove(session)
		auth.cookie.clear(res)

		return { redirect: '/login' }
	},
}
