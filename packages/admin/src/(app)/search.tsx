// The command search's dialog. The shell imports it on first use, so the
// command and dialog families stay out of every page's first load.

import { CommandDialog, CommandEmpty, CommandGroup, CommandInput, CommandItem, CommandList } from 'ajo-ui-playa/command'

type Link = { href: string; label: string; icon: string }

/** The pages and tasks the account may reach, filtered as the person types. */
export const SearchDialog = ({ open, onOpenChange, links, tasks, go }: {
	open: boolean
	onOpenChange: (open: boolean) => void
	links: Link[]
	tasks: Link[]
	go: (href: string) => void
}) => (
	<CommandDialog open={open} onOpenChange={onOpenChange} title="Search" description="Go to a page or start a task">
		<CommandInput autofocus placeholder="Search pages and tasks" />
		<CommandList>
			<CommandEmpty>Nothing matches. Try a page name, such as People.</CommandEmpty>
			{([['Go to', links], ['Tasks', tasks]] as const).map(([heading, items]) => items.length > 0 && (
				<CommandGroup key={heading} heading={heading}>
					{items.map(link => (
						<CommandItem key={link.label} value={link.label} onSelect={() => go(link.href)}>
							<span aria-hidden="true" class={link.icon} />
							{link.label}
						</CommandItem>
					))}
				</CommandGroup>
			))}
		</CommandList>
	</CommandDialog>
)
