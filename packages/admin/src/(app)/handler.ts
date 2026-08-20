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

import { env, hostname, onShutdown, readText, rssBytes, stat, statfs, uptimeSeconds, watchDirectory, writeAtomic } from 'ajo-admin-host'
import * as auth from 'ajo-kit-auth'
import type { Head, Request, Response } from 'ajo-kit'
import { emit } from 'ajo-kit/server'
import * as alerts from '../alerts'
import * as mailer from '../mailer'
import * as ops from '../ops'
import { operate } from './operate'
import { parseAppsState, type AppsRecord } from '../apps'
import { parseBackupState } from '../backup'
import { parseCertsState, type CertsRecord } from '../certs'
import { parseContainState } from '../contain'
import { parsePreviewsState } from '../previews'
import { parseSecurityState } from '../security'
import {
	parseCpuCount,
	parseHostState,
	parseLoadavg,
	parseMeminfo,
	parseUptime,
	publicName,
	type Data,
	type HostRecord,
} from '../host'
import * as scope from '../scope'
import { cpuBusy, parseCpuStat, ring, type CpuSample, type Ring } from '../metrics'
import { parsePortsState, type PortsRecord } from '../ports'
import { databaseFile, dirname } from '../path'

const STATE = env.get('AJO_STATE_FILE') ?? '/ajo/state/host.tsv'
const APPS = env.get('AJO_APPS_FILE') ?? '/ajo/state/apps/apps.tsv'
const OPS = env.get('AJO_OPS_RESULT') ?? '/ajo/state/ops/last.tsv'
const DATA = env.get('AJO_DATA_FILE') ?? '/ajo/state/data/data.tsv'
const IMAGES = env.get('AJO_IMAGES_FILE') ?? '/ajo/state/images/images.tsv'
const PORTS = env.get('AJO_PORTS_FILE') ?? '/ajo/state/ports/ports.tsv'
const CERTS = env.get('AJO_CERTS_FILE') ?? '/ajo/state/certs/certs.tsv'
const CONTAIN = env.get('AJO_CONTAIN_FILE') ?? '/ajo/state/contain/last.tsv'
const APP_BACKUPS = env.get('AJO_BACKUP_FILE') ?? '/ajo/state/backup/last.tsv'
const SECURITY = env.get('AJO_SECURITY_FILE') ?? '/ajo/state/security/security.tsv'
const PREVIEWS = env.get('AJO_PREVIEWS_FILE') ?? '/ajo/state/previews/previews.tsv'
// The filesystem the disk rule watches: the data leaf rides the host's root
// filesystem, so statfs on it measures the disk that actually fills.
const DB = databaseFile(env.get('DATABASE_PATH') ?? './database.sqlite')
const DATA_DIR = dirname(DB)
// The sealed backup artifact writes this after every verified export.
const BACKUP_RECEIPT = env.get('AJO_BACKUP_RECEIPT') ?? `${DATA_DIR}/backup-receipt.tsv`
// The watchdog's memory, persisted beside the database: a deploy replaces
// the container, and incidents already announced must not mail their opening
// again just because the process is new.
const ALERTS_STATE = env.get('AJO_ALERTS_FILE') ?? `${DATA_DIR}/alerts.json`

// Each source is wrapped on its own. A source that fails yields undefined, which
// the screen renders as an em dash; it never throws the request, and it never
// degrades into a zero.
const read = (path: string) => {
	try { return readText(path) }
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
const TICK_MS = Number(env.get('AJO_TICK_MS') ?? '') || 5_000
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
	alerts: { state: alerts.AlertState; view: alerts.AlertsView }
}
const shared = globalThis as { __ajoAdminLive?: LiveState }

const live = shared.__ajoAdminLive ??= (() => {
	const channel = { emit }
	const rings = { cpu: ring(SPAN), mem: ring(SPAN), load: ring(SPAN) }
	const revived = alerts.revive(read(ALERTS_STATE))
	const watchdog: LiveState['alerts'] = {
		state: revived,
		view: { channel: 'unconfigured', ran: 0, incidents: revived.incidents },
	}
	// Written only when the serialized state moves — normally once per
	// transition, never per tick. A failed write must not take the sampler
	// down; it only risks one duplicate opening mail on the next deploy.
	let held = JSON.stringify(revived)
	const persist = (state: alerts.AlertState) => {
		const next = JSON.stringify(state)
		if (next === held) return
		try {
			writeAtomic(ALERTS_STATE, next)
			held = next
		} catch {
			// Data leaf absent (dev without the mount): the state stays live-only.
		}
	}

	let settle: ReturnType<typeof setTimeout> | undefined
	const poke = () => {
		if (settle) return
		settle = setTimeout(() => {
			settle = undefined
			channel.emit('host')
		}, DEBOUNCE_MS)
		settle.unref?.()
	}
	for (const dir of new Set([dirname(STATE), dirname(APPS), dirname(OPS), dirname(DATA), dirname(IMAGES), dirname(PORTS), dirname(CERTS), dirname(CONTAIN), dirname(SECURITY), dirname(PREVIEWS)])) {
		try {
			watchDirectory(dir, poke)
		} catch {
			// Directory absent (dev without the state mount): the tick still emits.
		}
	}

	// The disk the alert rule watches, measured where it can fill: statfs on
	// the data leaf's directory. Absent (dev without the mount) is absent.
	const disk = () => {
		try {
			const disk = statfs(DATA_DIR)
			return { free: disk.freeBytes, total: disk.totalBytes }
		} catch {
			return undefined
		}
	}

	// The backup reading: the receipt's epoch when one exists, and the
	// database's age so a host that never exported can still owe one. Node
	// retains the former birth-time reading; the engine uses its only bounded
	// timestamp, mtime, as the conservative portable fallback.
	const backup = (): alerts.Reading['backup'] => {
		const text = read(BACKUP_RECEIPT)
		const taken = text === undefined ? undefined : alerts.parseBackupReceipt(text)
		let dataBorn: number | undefined
		try {
			const file = stat(DB)
			const born = file.birthtime ?? file.mtime
			dataBorn = born > 0 ? Math.floor(born) : undefined
		} catch {
			dataBorn = undefined
		}
		return { ...(taken !== undefined && { taken }), ...(dataBorn !== undefined && { dataBorn }) }
	}

	// One send, outcome recorded where the panel reads it: without a
	// heartbeat (declined on purpose — no daily "all good" mail), the
	// channel's own health has to be visible somewhere, and that somewhere
	// is the screen the operator already watches.
	const dispatch = (letter: { subject: string; text: string }) => {
		void mailer.post(letter.subject, letter.text).then(outcome => {
			watchdog.view = {
				...watchdog.view,
				sent: { at: Date.now(), ok: outcome.ok, ...(outcome.code && { code: outcome.code }), subject: letter.subject },
			}
			channel.emit('host')
		})
	}

	// The evaluator rides the sampler tick: transitions in, at most a few
	// mails out, and silence while nothing changes. It must never take the
	// sampler down with it.
	const guard = () => {
		try {
			const now = Date.now()
			const appsText = read(APPS)
			const opsText = read(OPS)
			const certsText = read(CERTS)
			const securityText = read(SECURITY)
			const containText = read(CONTAIN)
			const appBackupsText = read(APP_BACKUPS)
			const parsedOps = opsText === undefined ? undefined : ops.parseOpsResult(opsText)
			const reading: alerts.Reading = {
				now,
				apps: appsText === undefined ? { kind: 'missing' } : parseAppsState(appsText),
				ops: parsedOps?.kind === 'ok' ? parsedOps.record : undefined,
				disk: disk(),
				memory: of('/proc/meminfo', parseMeminfo),
				certs: certsText === undefined ? { kind: 'missing' } : parseCertsState(certsText),
				security: securityText === undefined ? { kind: 'missing' } : parseSecurityState(securityText),
				contain: containText === undefined ? { kind: 'missing' } : parseContainState(containText),
				appBackups: appBackupsText === undefined ? { kind: 'missing' } : parseBackupState(appBackupsText),
				previews: (() => {
					const text = read(PREVIEWS)
					return text === undefined ? { kind: 'missing' as const } : parsePreviewsState(text)
				})(),
				backup: backup(),
			}
			const result = alerts.evaluate(reading, watchdog.state)
			watchdog.state = result.state
			persist(result.state)
			watchdog.view = { ...watchdog.view, channel: mailer.channel(), ran: now, incidents: result.state.incidents }
			if (result.opened.length || result.closed.length) {
				const hostText = read(STATE)
				const parsedHost = hostText === undefined ? undefined : parseHostState(hostText)
				const site = parsedHost?.kind === 'ok'
					? publicName(parsedHost.record.hostname) ?? parsedHost.record.hostname
					: 'host'
				for (const incident of result.opened) dispatch(alerts.opening(incident, site))
				for (const incident of result.closed) dispatch(alerts.closing(incident, site, now))
			}
		} catch {
			// The sampler must never die of its watchdog.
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
		guard()
		channel.emit('host')
	}
	sample()
	const ticker = setInterval(sample, TICK_MS)
	// Node lets unref'd timers die with the process; the engine reactor has
	// no unref, so the sampler must clear itself or SIGTERM never drains.
	ticker.unref?.()
	onShutdown(() => clearInterval(ticker))

	return { rings, channel, alerts: watchdog }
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

/** And for the port registry: absent until the first claim publishes it. */
const ports = (): PortsRecord => {
	const text = read(PORTS)
	return text === undefined ? { kind: 'missing' } : parsePortsState(text)
}

/** And for the certs projection: the host's word on which names serve. */
const certs = (): CertsRecord => {
	const text = read(CERTS)
	return text === undefined ? { kind: 'missing' } : parseCertsState(text)
}

// The read boundary: the alerts view splits here too — a scoped viewer gets
// the incidents about their Apps and nothing of the mail channel, which is
// the operator's to configure and to watch.
const watchdog = (view: alerts.AlertsView, visible: Set<string> | undefined): Data['alerts'] => {
	if (!visible) return view
	return { ran: view.ran, incidents: scope.incidents(view.incidents, visible) }
}

export async function page(req: Request): Promise<Data> {
	req.track?.('host')
	const opsText = read(OPS)
	const visible = await scope.held(req)
	return {
		host: state(),
		apps: scope.apps(apps(), visible),
		ports: scope.ports(ports(), visible),
		certs: scope.certs(certs(), visible),
		ops: scope.ops(opsText === undefined ? { kind: 'missing' } : ops.parseOpsResult(opsText), visible),
		operable: ops.available(),
		self: {
			name: hostname(),
			uptime: uptimeSeconds(),
			rss: rssBytes(),
		},
		memory: of('/proc/meminfo', parseMeminfo),
		load: of('/proc/loadavg', parseLoadavg),
		uptime: of('/proc/uptime', parseUptime),
		cpus: of('/proc/cpuinfo', parseCpuCount),
		alerts: watchdog(live.alerts.view, visible),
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

export const actions = {

	// The typed write lives in operate.ts, shared with the App detail route:
	// same gate, same confirmation rule, wherever the button lived.
	operate,

	signout: async (req: Request, res: Response) => {
		const session = auth.cookie.read(req)

		if (session) await auth.session.remove(session)
		auth.cookie.clear(res)

		return { redirect: '/login' }
	},
}
