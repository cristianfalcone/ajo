// The versions of one App the host keeps, which one it runs, and the two ways
// a version changes: activating a stored one here, or deploying a new one with
// `kit deploy` from the App's checkout, which the Deploy dialog spells out.

import type { Stateful } from 'ajo'
import {
	AlertDialog,
	AlertDialogAction,
	AlertDialogCancel,
	AlertDialogContent,
	AlertDialogDescription,
	AlertDialogFooter,
	AlertDialogHeader,
	AlertDialogTitle,
	AlertDialogTrigger,
} from 'ajo-ui-playa/alert-dialog'
import { Button, buttonVariants } from 'ajo-ui-playa/button'
import { Chip } from 'ajo-ui-playa/chip'
import { Dialog, DialogClose, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle, DialogTrigger } from 'ajo-ui-playa/dialog'
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from 'ajo-ui-playa/table'
import { TypographyInlineCode, TypographyMuted } from 'ajo-ui-playa/typography'
import { baseOf, trackOf } from '../../../group'
import { created } from '../../../host'
import type { ImageRow } from '../../../images'
import { ProjectionAlert } from '../../../parts'
import { Status } from '../../../status'
import type { Detail } from './handler'

/** A version the host mints, `v` and its epoch: the one shape activation takes. */
const MINTED = /^v[1-9][0-9]*$/

const number = (tag: string) => MINTED.test(tag) ? Number(tag.slice(1)) : 0

/** The Versions tab. Activation is offered while the App is stopped, the only state the host accepts it in. */
export const Versions = ({ data, running, busy, run }: {
	data: Detail
	/** The App's inventory row, when the host lists it. */
	running?: { state: string; image: string }
	busy: boolean
	run: (verb: string, app: string, arg?: string) => void
}) => {
	if (data.images.kind !== 'ok' || data.images.record.result === 'degraded') return (
		<ProjectionAlert record={data.images} noun="images" path="/ajo/state/images/images.tsv" schema="ajo.images.state/v1" every="once a minute" />
	)

	const mine = data.images.record.rows
		.filter(image => image.repository === `localhost/${data.name}`)
		.sort((first, second) => number(second.tag) - number(first.tag) || (second.created < first.created ? -1 : 1))
	const newest = mine.find(image => MINTED.test(image.tag))?.tag
	const current = mine.find(image => running?.image === `${image.repository}:${image.tag}`)?.tag
	const switchable = data.operable && running !== undefined && running.state !== 'running'
	const orphans = data.images.record.dangling.length

	return (
		<div class="flex flex-col gap-4">
			{data.operable && running?.state === 'running' && (
				<TypographyMuted>To activate another version, stop {data.name} first.</TypographyMuted>
			)}
			{mine.length === 0 ? (
				<TypographyMuted>
					No version of {data.name} is on this host. If it runs anyway, its image was renamed or removed after it started.
				</TypographyMuted>
			) : (
				<Table aria-label={`Versions of ${data.name}`}>
					<TableHeader>
						<TableRow>
							<TableHead>Version</TableHead>
							<TableHead class="max-sm:hidden">Deployed</TableHead>
							<TableHead class="text-end max-sm:hidden">Size</TableHead>
							<TableHead class="max-sm:hidden">State</TableHead>
							{switchable && <TableHead><span class="sr-only">Actions</span></TableHead>}
						</TableRow>
					</TableHeader>
					<TableBody>
						{mine.map(image => (
							<TableRow key={image.tag}>
								{/* On a phone the date, size and state go under the version, so Activate stays in view. */}
								<TableCell>
									<span class="flex items-center gap-2">
										<bdi class="font-mono">{image.tag}</bdi>
										{image.tag === newest && <Chip variant="outline">Newest</Chip>}
									</span>
									<span class="block text-muted-foreground sm:hidden">{created(image.created)}, {image.size}</span>
									{image.tag === current && <span class="block sm:hidden"><Status state={running!.state} /></span>}
								</TableCell>
								<TableCell class="text-muted-foreground max-sm:hidden">{created(image.created)}</TableCell>
								<TableCell class="text-end tabular-nums max-sm:hidden">{image.size}</TableCell>
								<TableCell class="max-sm:hidden">{image.tag === current ? <Status state={running!.state} /> : <span class="text-muted-foreground">On host</span>}</TableCell>
								{switchable && (
									<TableCell class="text-end">
										{image.tag === current ? null : MINTED.test(image.tag) ? (
											<Activate name={data.name} image={image} current={current} older={number(image.tag) < number(newest ?? '')} busy={busy} run={run} />
										) : (
											<span class="text-muted-foreground">Not a minted version</span>
										)}
									</TableCell>
								)}
							</TableRow>
						))}
					</TableBody>
				</Table>
			)}
			<TypographyMuted>
				The host keeps the newest three versions of every App. Activating one replaces the container; if the version does not answer, the host starts the one it replaced again.
			</TypographyMuted>
			{orphans > 0 && (
				<TypographyMuted>
					{orphans} unnamed {orphans === 1 ? 'image is' : 'images are'} on the host: a replaced version loses its name, and nothing says which App it belonged to.
				</TypographyMuted>
			)}
		</div>
	)
}

/**
 * Activates a stored version. An older one than the newest first asks: the
 * App's data and migrations stay as the newest version left them.
 */
const Activate = ({ name, image, current, older, busy, run }: {
	name: string
	image: ImageRow
	current?: string
	older: boolean
	busy: boolean
	run: (verb: string, app: string, arg?: string) => void
}) => {
	const label = <>Activate<span class="sr-only"> {image.tag}</span></>
	const activate = () => run('activate', name, image.tag)
	if (!older) return <Button type="button" size="sm" variant="outline" disabled={busy} set:onclick={activate}>{label}</Button>
	return (
		<AlertDialog>
			<AlertDialogTrigger class={buttonVariants({ variant: 'outline', size: 'sm' })} disabled={busy}>{label}</AlertDialogTrigger>
			{/* The dialog renders inside its table cell, whose text does not wrap. */}
			<AlertDialogContent class="whitespace-normal">
				<AlertDialogHeader>
					<AlertDialogTitle>Activate <bdi class="font-mono">{image.tag}</bdi>?</AlertDialogTitle>
					<AlertDialogDescription>
						{name} starts on this older version. Its data and database migrations stay as the newest version left them, so {image.tag} must be able to read them.
						{current && ` If it does not answer, the host starts ${current} again.`}
					</AlertDialogDescription>
				</AlertDialogHeader>
				<AlertDialogFooter>
					<AlertDialogCancel>Cancel</AlertDialogCancel>
					<AlertDialogAction set:onclick={activate}>Activate {image.tag}</AlertDialogAction>
				</AlertDialogFooter>
			</AlertDialogContent>
		</AlertDialog>
	)
}

const COMMAND = 'pnpm kit deploy'

/** The page's primary action: how to deploy a new version, with the command to copy. */
export const Deploy: Stateful<{ name: string; site?: string }> = function* (args) {
	let copied = false
	let problem = ''

	const copy = async () => {
		try {
			await navigator.clipboard.writeText(COMMAND)
			this.next(() => { copied = true; problem = '' })
		} catch {
			this.next(() => { problem = 'Copy failed. Select the command and copy it.' })
		}
	}

	for (args of this) {
		const app = baseOf(args.name)
		const track = trackOf(args.name)
		const branch = track === 'production' ? 'the main branch' : track === 'staging' ? 'the staging branch' : 'the branch of this preview'
		yield (
			<Dialog onOpenChange={() => this.next(() => { copied = false; problem = '' })}>
				<DialogTrigger class={buttonVariants()}>
					<span aria-hidden="true" class="i-lucide-upload" />
					Deploy
				</DialogTrigger>
				<DialogContent>
					<DialogHeader>
						<DialogTitle>Deploy a new version</DialogTitle>
						<DialogDescription>Run this in the checkout of {app}, on {branch}. The new version shows in Versions once the host runs it.</DialogDescription>
					</DialogHeader>
					<div class="navy flex items-center justify-between gap-2 rounded-lg py-1 ps-4 pe-1">
						<code dir="ltr" class="min-w-0 font-mono text-sm">{COMMAND}</code>
						<Button type="button" size="sm" variant="ghost" set:onclick={copy}>
							<span aria-hidden="true" class={copied ? 'i-lucide-check' : 'i-lucide-copy'} />
							{copied ? 'Copied' : 'Copy'}
						</Button>
					</div>
					{problem && <p role="alert" class="text-sm text-danger">{problem}</p>}
					<TypographyMuted>
						The App's <TypographyInlineCode>package.json</TypographyInlineCode> names it{' '}
						<TypographyInlineCode>{app}</TypographyInlineCode> and this host in{' '}
						<TypographyInlineCode>kit.host</TypographyInlineCode>{args.site ? <>, <TypographyInlineCode>{args.site}</TypographyInlineCode></> : ''}.
						The command sends the version over SSH with a key, or over HTTPS with an App token from{' '}
						<a href="/account/tokens" class="text-link underline underline-offset-4">Access tokens</a>.
					</TypographyMuted>
					<DialogFooter>
						<DialogClose class={buttonVariants({ variant: 'secondary' })}>Close</DialogClose>
					</DialogFooter>
				</DialogContent>
			</Dialog>
		)
	}
}

Deploy.attrs = { class: 'contents' }
