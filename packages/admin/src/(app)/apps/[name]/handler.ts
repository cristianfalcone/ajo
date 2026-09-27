// The App detail screen's reads: the App's row from the same apps projection
// the Host screen parses, and the App's own log — the k8s-file conmon writes
// on the host, arriving through the --ops bundle's read-only mount. The kit
// guard plugin keeps this module out of the client graph.
//
// Live like everything else: this route tracks its own topic, and a lazy
// per-App directory watcher emits on it when conmon writes. The `host` topic
// is tracked too, so the row updates when the apps projection republishes.

import { readBytes, stat } from 'ajo-admin-host'
import * as auth from 'ajo-kit-auth'
import type { Head, Request } from 'ajo-kit'
import { Failure } from 'ajo-kit'
import { TARGET, baseOf } from '../../../group'
import * as ops from '../../../ops'
import * as scope from '../../../scope'
import { parseAppsState, type AppsRecord } from '../../../apps'
import { domainApp } from '../../../domains'
import { domains } from '../../../domain-ops'
import { parseBackupState, type BackupRecord } from '../../../backup'
import { parseCertsState, type CertsRecord } from '../../../certs'
import { APPS, BACKUPS, CERTS, HOST, IMAGES, LOGS, PORTS, PREVIEWS, USAGE, load, watch } from '../../../files'
import { mounted, type Receipt } from '../../../hostops'
import { parseLogWindow, type LogView } from '../../../logs'
import { parseImagesState, type ImagesRecord } from '../../../images'
import { parseUsageState, type UsageRecord } from '../../../usage'
import { parseHostState, publicName } from '../../../host'
import { parsePortsState, type PortsRecord } from '../../../ports'
import { parsePreviewsState, type PreviewsRecord } from '../../../previews'
import { operate } from '../../operate'
import { join } from '../../../path'

/** How much of the file the view holds: the tail window, then a line cap. */
const WINDOW_BYTES = 64 * 1024

/** Tails the log without loading the whole capped file into memory. */
const tail = (path: string): LogView => {
	try {
		const size = stat(path).size
		const start = Math.max(0, size - WINDOW_BYTES)
		return parseLogWindow(new TextDecoder().decode(readBytes(path, start, Math.min(size, WINDOW_BYTES))), size, start === 0)
	} catch {
		return { kind: 'missing' }
	}
}

// conmon's writes are chatty, so the debounce is wider than the state
// watchers'; the emit is per-App, so only this route's open loaders re-run.
const DEBOUNCE_MS = 300

export type Detail = {
	name: string
	apps: AppsRecord
	/** The lifecycle receipts of the viewer's Apps, newest first. */
	ops: Receipt[]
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

export async function page(req: Request): Promise<Detail> {
	const name = String(req.params.name ?? '')
	// A URL segment that does not match never touches the filesystem: the
	// name IS the path component, and the bounded label grammar cannot produce
	// `.`, `..` or a separator.
	if (!TARGET.test(name)) throw new Failure(404, 'No such App')

	// A scoped user reaches only the Apps their teams claim; an App outside
	// the claims does not exist for them — the same 404, not a 403 that would
	// confirm the name.
	const visible = await scope.held(req)
	if (visible && !visible.has(baseOf(name))) throw new Failure(404, 'No such App')

	req.track?.('host')
	req.track?.(`app:${name}`)
	// A lazy per-App watcher, kept for the process lifetime; an absent log
	// directory (the App predates the log leaf) is tried again on the next visit.
	watch(join(LOGS, name), `app:${name}`, DEBOUNCE_MS)

	const host = load(HOST, parseHostState)
	const site = host.kind === 'ok' ? publicName(host.record.hostname) : undefined

	return {
		name,
		apps: scope.rows(load(APPS, parseAppsState), visible, row => row.name),
		ops: scope.ops(ops.receipts(), visible),
		operable: mounted(),
		log: tail(join(LOGS, name, 'ctr.log')),
		usage: scope.rows(load(USAGE, parseUsageState), visible, row => row.app),
		images: scope.images(load(IMAGES, parseImagesState), visible),
		ports: scope.rows(load(PORTS, parsePortsState), visible, row => row.app),
		certs: scope.certs(load(CERTS, parseCertsState), visible, site, domains()),
		backups: scope.rows(load(BACKUPS, parseBackupState), visible, row => row.app),
		previews: scope.rows(load(PREVIEWS, parsePreviewsState), visible, row => row.name),
		site,
		manageSettings: auth.can(req.user!.abilities, 'config:manage') && domainApp(name),
	}
}

export async function head(req: Request): Promise<Head> {
	return { title: `${String(req.params.name ?? 'App')} · App` }
}

export const actions = { operate }
