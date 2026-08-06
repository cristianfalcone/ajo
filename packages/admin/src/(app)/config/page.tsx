// Three cards, in decreasing order of what the panel can promise: its own
// settings (with provenance), the mounts it can test, and the host-image
// facts it refuses to quote because nothing projects them yet. The design's
// editable/image/immutable tags become env/default/present/absent — words
// this process can actually stand behind.

import type { PageArgs } from 'ajo-kit'
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from 'ajo-ui-playa/card'
import Chip from 'ajo-ui-playa/chip'
import { Skeleton } from 'ajo-ui-playa/skeleton'
import { Table, TableBody, TableCaption, TableCell, TableHead, TableHeader, TableRow } from 'ajo-ui-playa/table'
import { TypographyH2, TypographyMuted } from 'ajo-ui-playa/typography'
import type { Mount, Setting } from './handler'

type Data = { panel: Setting[]; mounts: Mount[] }

const cell = 'font-mono text-xs'

// Facts of the host image, deliberately without values: quoting them from
// this container would be inventing them.
const IMAGE: [string, string][] = [
	['TLS authority', 'baked into the host image; staging until phase 5'],
	['public ports', 'the host’s nginx owns 80 and 443; this panel only ever sees loopback'],
	['host image version', 'not written into any projection yet'],
]

// `!data` alone: an absent payload is a loading frame (hydration and
// navigation both pass them with loading already false — live 2026-08-06),
// never a report of absence.
export default ({ data }: PageArgs<Data>) => !data ? (
	<main class="mx-auto flex max-w-6xl flex-col gap-6 px-6 py-8" aria-busy="true">
		<div class="flex flex-col gap-2">
			<Skeleton class="h-8 w-48" />
			<Skeleton class="h-4 w-96" />
		</div>
		<Skeleton class="h-56" />
		<Skeleton class="h-40" />
		<Skeleton class="h-48" />
	</main>
) : (
	<main class="mx-auto flex max-w-6xl flex-col gap-6 px-6 py-8">
		<header>
			<TypographyH2 class="border-b-0">Configuration</TypographyH2>
			<TypographyMuted>
				Almost everything is read-only. What is immutable shows as immutable: changing it means
				replacing the host image, not editing a field.
			</TypographyMuted>
		</header>

		<Card>
			<CardHeader>
				<CardTitle>Panel</CardTitle>
				<CardDescription>This process's own settings, with where each value came from</CardDescription>
			</CardHeader>
			<CardContent>
				<Table>
					<TableHeader>
						<TableRow>
							<TableHead>Setting</TableHead>
							<TableHead>Value</TableHead>
							<TableHead>Source</TableHead>
						</TableRow>
					</TableHeader>
					<TableBody>
						{(data?.panel ?? []).map(row => (
							<TableRow key={row.key}>
								<TableCell>{row.key}</TableCell>
								<TableCell class={`${cell} whitespace-normal break-all`}>{row.value}</TableCell>
								<TableCell>
									<Chip variant={row.source === 'env' ? 'secondary' : 'outline'}>{row.source}</Chip>
								</TableCell>
							</TableRow>
						))}
					</TableBody>
					<TableCaption>
						env means the deployment set it; default means the code's fallback is in effect. The
						relying party is for life — see the passkey re-registration note in People when it changes.
					</TableCaption>
				</Table>
			</CardContent>
		</Card>

		<Card>
			<CardHeader>
				<CardTitle>Mounts</CardTitle>
				<CardDescription>What the host actually bind-mounted into this container</CardDescription>
			</CardHeader>
			<CardContent>
				<Table>
					<TableHeader>
						<TableRow>
							<TableHead>Path</TableHead>
							<TableHead>State</TableHead>
						</TableRow>
					</TableHeader>
					<TableBody>
						{(data?.mounts ?? []).map(mount => (
							<TableRow key={mount.path}>
								<TableCell class={`${cell} whitespace-normal break-all`}>{mount.path}</TableCell>
								<TableCell>
									<Chip variant={mount.present ? 'success' : 'warning'}>
										{mount.present ? 'present' : 'absent'}
									</Chip>
								</TableCell>
							</TableRow>
						))}
					</TableBody>
					<TableCaption>
						Absent is a real deployment state, not an error: dev runs without the state mounts and
						the screen must say so plainly.
					</TableCaption>
				</Table>
			</CardContent>
		</Card>

		<Card>
			<CardHeader>
				<CardTitle>Host image</CardTitle>
				<CardDescription>Facts that belong to the host, not to this panel</CardDescription>
			</CardHeader>
			<CardContent>
				<Table>
					<TableHeader>
						<TableRow>
							<TableHead>Fact</TableHead>
							<TableHead>Why there is no value here</TableHead>
							<TableHead>State</TableHead>
						</TableRow>
					</TableHeader>
					<TableBody>
						{IMAGE.map(([fact, why]) => (
							<TableRow key={fact}>
								<TableCell>{fact}</TableCell>
								<TableCell class="whitespace-normal text-xs text-muted-foreground">{why}</TableCell>
								<TableCell><Chip variant="outline">not projected</Chip></TableCell>
							</TableRow>
						))}
					</TableBody>
					<TableCaption>
						Quoting these from inside a tenant container would be inventing them. They gain values
						when the host projects them, the same way the boot record arrived.
					</TableCaption>
				</Table>
			</CardContent>
		</Card>
	</main>
)
