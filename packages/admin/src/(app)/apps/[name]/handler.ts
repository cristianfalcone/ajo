import { domains } from '../../../domain-ops'
// The App detail screen's reads: the App's row from the same apps projection
// the Host screen parses, and the App's own log — the k8s-file conmon writes
// on the host, arriving through the --ops bundle's read-only mount. The kit
// guard plugin keeps this module out of the client graph.
//
// Live like everything else: this route tracks its own topic, and a lazy
// per-App directory watcher emits on it when conmon writes. The `host` topic
// is tracked too, so the row updates when the apps projection republishes.

import { env, readRange, readText, stat, watchDirectory } from 'ajo-admin-host'
import * as auth from 'ajo-kit-auth'
import type { Head, Request } from 'ajo-kit'
import { Failure } from 'ajo-kit'
import { emit } from 'ajo-kit/server'
import { baseOf } from '../../../group'
import * as ops from '../../../ops'
import * as scope from '../../../scope'
import { parseAppsState, type AppsRecord } from '../../../apps'
import { domainApp } from '../../../domains'
import { parseBackupState, type BackupRecord } from '../../../backup'
import { parseCertsState, type CertsRecord } from '../../../certs'
import { parseLogWindow, type LogView } from '../../../logs'
import { parseImagesState, type ImagesRecord } from '../../../images'
import { parseUsageState, type UsageRecord } from '../../../usage'
import { parseHostState, publicName } from '../../../host'
import { parsePortsState, type PortsRecord } from '../../../ports'
import { parsePreviewsState, type PreviewsRecord } from '../../../previews'
import { operate } from '../../operate'
import { join } from '../../../path'

const APPS = env.get('AJO_APPS_FILE') ?? '/ajo/state/apps/apps.tsv'
const LOGS = env.get('AJO_LOGS_DIR') ?? '/ajo/logs'
const DATA = env.get('AJO_DATA_FILE') ?? '/ajo/state/data/data.tsv'
const IMAGES = env.get('AJO_IMAGES_FILE') ?? '/ajo/state/images/images.tsv'
const STATE = env.get('AJO_STATE_FILE') ?? '/ajo/state/host.tsv'
const PORTS = env.get('AJO_PORTS_FILE') ?? '/ajo/state/ports/ports.tsv'

// The exact shape port-claim holds names to: `<app>` or `<env>.<app>`, one
// dot at most, every segment a valid label. A URL segment that does not
// match never touches the filesystem: the name IS the path component, and
// validation-before-join is what makes that safe — the label grammar cannot
// produce `.` or `..` or a separator.
const NAME = /^[a-z0-9](?:[a-z0-9-]{0,30}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,30}[a-z0-9])?)?$/

/** How much of the file the view holds: the tail window, then a line cap. */
const WINDOW_BYTES = 64 * 1024

const read = (path: string) => {
	try { return readText(path) }
	catch { return undefined }
}

/** Tails the log without loading the whole capped file into memory. */
const tail = (path: string): LogView => {
	try {
		const size = stat(path).size
		const start = Math.max(0, size - WINDOW_BYTES)
		return parseLogWindow(readRange(path, start, Math.min(size, WINDOW_BYTES)), size, start === 0)
	} catch {
		return { kind: 'missing' }
	}
}

// One watcher per App directory, created on first visit, kept for the process
// lifetime on globalThis so dev reloads find them instead of stacking new
// ones. conmon's writes are chatty, so the debounce is wider than the state
// watchers'; the emit is per-App, so only this route's open loaders re-run.
const DEBOUNCE_MS = 300
type LogWatchers = { watchers: Map<string, () => void>; channel: { emit: typeof emit } }
const shared = globalThis as { __ajoAdminLogWatch?: LogWatchers }
const live = shared.__ajoAdminLogWatch ??= { watchers: new Map(), channel: { emit } }
live.channel.emit = emit

const observe = (name: string) => {
	if (live.watchers.has(name)) return
	try {
		let settle: ReturnType<typeof setTimeout> | undefined
		const dispose = watchDirectory(join(LOGS, name), () => {
			if (settle) return
			settle = setTimeout(() => {
				settle = undefined
				live.channel.emit(`app:${name}`)
			}, DEBOUNCE_MS)
			settle.unref?.()
		})
		live.watchers.set(name, dispose)
	} catch {
		// Directory absent: the App predates the log leaf, or the logs mount
		// is not there. The view says so; the next visit tries again.
	}
}

export type Detail = {
	name: string
	apps: AppsRecord
	ops: ReturnType<typeof ops.parseOpsResult> | { kind: 'missing' }
	operable: boolean
	log: LogView
	usage: UsageRecord
	images: ImagesRecord
	/** The port registry: the loopback port this App's name keeps for life. */
	ports: PortsRecord
	/** The certs projection: whether this name's URL actually serves yet. */
	certs: CertsRecord
	/** The previews projection: which of this App's previews expire when. */
	previews: PreviewsRecord
	/** The backup projection: this leaf's last verified archive, if any. */
	backups: BackupRecord
	/** The host's public name, when the boot record carries one. The App's URL
	 * is derived from it, never stored anywhere per App. */
	site?: string
	manageSettings?: boolean
}

const OPS = env.get('AJO_OPS_RESULT') ?? '/ajo/state/ops/last.tsv'
const CERTS = env.get('AJO_CERTS_FILE') ?? '/ajo/state/certs/certs.tsv'
const BACKUPS = env.get('AJO_BACKUP_FILE') ?? '/ajo/state/backup/last.tsv'
const PREVIEWS = env.get('AJO_PREVIEWS_FILE') ?? '/ajo/state/previews/previews.tsv'

export async function page(req: Request): Promise<Detail> {
	const name = String(req.params.name ?? '')
	if (!NAME.test(name)) throw new Failure(404, 'No such App')

	// A scoped user reaches only the Apps their teams claim; an App outside
	// the claims does not exist for them — the same 404, not a 403 that would
	// confirm the name.
	const visible = await scope.held(req)
	if (visible && !visible.has(baseOf(name))) throw new Failure(404, 'No such App')

	req.track?.('host')
	req.track?.(`app:${name}`)
	observe(name)

	const appsText = read(APPS)
	const opsText = read(OPS)
	const usageText = read(DATA)
	const imagesText = read(IMAGES)
	const portsText = read(PORTS)
	const certsText = read(CERTS)
	const backupsText = read(BACKUPS)
	const previewsText = read(PREVIEWS)
	const hostText = read(STATE)
	const host = hostText === undefined ? undefined : parseHostState(hostText)
	const site = host?.kind === 'ok' ? publicName(host.record.hostname) : undefined

	return {
		name,
		apps: scope.apps(appsText === undefined ? { kind: 'missing' } : parseAppsState(appsText), visible),
		ops: scope.ops(opsText === undefined ? { kind: 'missing' } : ops.parseOpsResult(opsText), visible),
		operable: ops.available(),
		log: tail(join(LOGS, name, 'ctr.log')),
		usage: scope.usage(usageText === undefined ? { kind: 'missing' } : parseUsageState(usageText), visible),
		images: scope.images(imagesText === undefined ? { kind: 'missing' } : parseImagesState(imagesText), visible),
		ports: scope.ports(portsText === undefined ? { kind: 'missing' } : parsePortsState(portsText), visible),
		certs: scope.certs(certsText === undefined ? { kind: 'missing' } : parseCertsState(certsText), visible, site, domains()),
		backups: scope.backups(backupsText === undefined ? { kind: 'missing' } : parseBackupState(backupsText), visible),
		previews: scope.previews(previewsText === undefined ? { kind: 'missing' } : parsePreviewsState(previewsText), visible),
		site: !req.token || req.token.subject === null ? site : undefined,
		manageSettings: (() => {
			try { auth.authorize(req, 'config:manage'); return domainApp(name) && Boolean(req.session) && !req.token && !/^\s*Bearer(?:\s|$)/i.test(req.headers.authorization ?? '') } catch { return false }
		})(),
	}
}

export async function head(req: Request): Promise<Head> {
	return { title: `${String(req.params.name ?? 'App')} · App` }
}

export const actions = { operate }
