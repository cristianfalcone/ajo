// Read projections, sample host metrics and publish authenticated live payloads.

import { hostname, onShutdown, rssBytes, stat, statfs, uptimeSeconds, writeAtomic } from 'ajo-admin-host'
import * as auth from 'ajo-kit-auth'
import type { Head, Request, Response } from 'ajo-kit'
import { env } from 'ajo-kit/platform'
import * as alerts from '../alerts'
import * as mailer from '../mailer'
import * as ops from '../ops'
import { operate } from './operate'
import { parseAppsState } from '../apps'
import { parseBackupState } from '../backup'
import { parseCertsState } from '../certs'
import { parseContainState } from '../contain'
import { domains } from '../domain-ops'
import type { DomainsRecord } from '../domains'
import { APPS, BACKUPS, CERTS, CONTAIN, DATA, DOMAIN_RESULTS, DOMAINS, HOST, IMAGES, OPS, PORTS, PREVIEWS, SECURITY, USAGE, load, read, signal, watch } from '../files'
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
} from '../host'
import * as scope from '../scope'
import { cpuBusy, parseCpuStat, ring, type CpuSample, type Ring } from '../metrics'
import { parsePortsState } from '../ports'
import { dirname, join } from '../path'

// The database the kit opens beneath the data leaf; its age says how long a
// host that never exported has owed a backup.
const DATABASE = join(DATA, (env('DATABASE_PATH') ?? 'database.sqlite').replace(/^\.\//, ''))
// The sealed backup artifact writes this after every verified export.
const BACKUP_RECEIPT = join(DATA, 'backup-receipt.tsv')
// The watchdog's memory, persisted beside the database: a deploy replaces
// the container, and incidents already announced must not mail their opening
// again just because the process is new.
const ALERTS_STATE = join(DATA, 'alerts.json')

// Each source is wrapped on its own. A source that fails yields undefined, which
// the screen renders as an em dash; it never throws the request, and it never
// degrades into a zero.
const of = <T>(path: string, parse: (text: string) => T | undefined) => {
	const text = read(path)
	return text === undefined ? undefined : parse(text)
}

// Every projection directory is watched, with a 100 ms debounce folding one
// publish's burst of events into one emit.
//
// Reliability is layered, not assumed: a watcher can fail to start (the mount
// absent in dev) or die silently (inotify exhaustion), so the sampler tick
// re-emits every five seconds regardless. The push rate is bounded by the
// debounce and the tick — not by the kit's hash gate, which this payload
// defeats on every read (uptime, rss and the rings all move). The host keeps
// its own net too: the projection cron rewrites apps.tsv every minute even
// when no event fired.
const DEBOUNCE_MS = 100
const TICK_MS = Number(env('AJO_TICK_MS') ?? '') || 5_000
const SPAN = 360

// The singleton lives on globalThis so a dev reload finds the running
// sampler's rings instead of empty ones no interval feeds; its emits go
// through files.ts, which follows the reloaded graph.
type LiveState = {
	rings: { cpu: Ring; mem: Ring; load: Ring }
	alerts: { state: alerts.AlertState; view: alerts.AlertsView }
}
const shared = globalThis as { __ajoAdminLive?: LiveState }

const live = shared.__ajoAdminLive ??= (() => {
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

	for (const path of [HOST, APPS, OPS, USAGE, IMAGES, PORTS, CERTS, CONTAIN, SECURITY, PREVIEWS, DOMAINS]) watch(dirname(path), 'host', DEBOUNCE_MS)
	watch(DOMAIN_RESULTS, 'host', DEBOUNCE_MS)

	// The disk the alert rule watches, measured where it can fill: statfs on
	// the data leaf's directory. Absent (dev without the mount) is absent.
	const disk = () => {
		try {
			const disk = statfs(DATA)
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
			const file = stat(DATABASE)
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
			signal('host')
		})
	}

	// The evaluator rides the sampler tick: transitions in, at most a few
	// mails out, and silence while nothing changes. It must never take the
	// sampler down with it.
	const guard = () => {
		try {
			const now = Date.now()
			const parsedOps = load(OPS, ops.parseOpsResult)
			const reading: alerts.Reading = {
				now,
				apps: load(APPS, parseAppsState),
				ops: parsedOps.kind === 'ok' ? parsedOps.record : undefined,
				disk: disk(),
				memory: of('/proc/meminfo', parseMeminfo),
				certs: load(CERTS, parseCertsState),
				security: load(SECURITY, parseSecurityState),
				contain: load(CONTAIN, parseContainState),
				appBackups: load(BACKUPS, parseBackupState),
				previews: load(PREVIEWS, parsePreviewsState),
				backup: backup(),
			}
			const result = alerts.evaluate(reading, watchdog.state)
			watchdog.state = result.state
			persist(result.state)
			watchdog.view = { ...watchdog.view, channel: mailer.view().label, ran: now, incidents: result.state.incidents }
			if (result.opened.length || result.closed.length) {
				const parsedHost = load(HOST, parseHostState)
				const site = parsedHost.kind === 'ok'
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
		signal('host')
	}
	sample()
	const ticker = setInterval(sample, TICK_MS)
	// Node lets unref'd timers die with the process; the engine reactor has
	// no unref, so the sampler must clear itself or SIGTERM never drains.
	ticker.unref?.()
	onShutdown(() => clearInterval(ticker))

	return { rings, alerts: watchdog }
})()

// The read boundary: the alerts view splits here too — a scoped viewer gets
// the incidents about their Apps and nothing of the mail channel, which is
// the operator's to configure and to watch.
const watchdog = (view: alerts.AlertsView, visible: Set<string> | undefined, site?: string, registered?: DomainsRecord): Data['alerts'] => {
	if (!visible) return view
	return { ran: view.ran, incidents: scope.incidents(view.incidents, visible, site, registered) }
}

export async function page(req: Request): Promise<Data> {
	// The Host identity, process and metrics are the operator's: a scoped
	// viewer gets their Apps, the public name their URLs need, and nothing else.
	const visible = await scope.held(req)
	req.track?.('host')
	const host = load(HOST, parseHostState)
	const site = host.kind === 'ok' ? publicName(host.record.hostname) : undefined
	const registered = domains()
	const payload: Data = {
		site,
		apps: scope.rows(load(APPS, parseAppsState), visible, row => row.name),
		ports: scope.rows(load(PORTS, parsePortsState), visible, row => row.app),
		certs: scope.certs(load(CERTS, parseCertsState), visible, site, registered),
		ops: scope.ops(load(OPS, ops.parseOpsResult), visible),
		operable: ops.available(),
		alerts: watchdog(live.alerts.view, visible, site, registered),
	}
	if (visible) return payload
	return {
		...payload,
		host,
		self: {
			name: hostname(),
			uptime: uptimeSeconds(),
			rss: rssBytes(),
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

// Also the layout head of every nested screen, so it reads its own visibility
// instead of trusting the entry it is handed.
export async function head(req: Request): Promise<Head> {
	const host = await scope.held(req) ? undefined : load(HOST, parseHostState)
	return { title: host?.kind === 'ok' ? `Host · ${host.record.hostname}` : 'Host' }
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

	// Return the resolved account identity and grants to the authenticated shell.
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
