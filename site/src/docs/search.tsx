import type { Stateful } from 'ajo'
import { hotkey } from 'ajo-cloves'
import { navigate } from 'ajo-kit'
import { Command, CommandEmpty, CommandInput, CommandItem, CommandList } from 'ajo-ui/command'
import { Dialog, DialogContent, DialogDescription, DialogTitle, DialogTrigger } from 'ajo-ui/dialog'
import { Search as Glass } from '../components/icons'
import type { Entry } from './nav'

/** Ranks passages: every word must appear; headings and titles weigh more than body text. */
export function rank(entries: Entry[], query: string, limit = 12): Entry[] {
  const words = query.toLowerCase().split(/\s+/).filter(Boolean)
  if (!words.length) return []
  const scored: [number, Entry][] = []
  for (const entry of entries) {
    const heading = (entry.heading ?? '').toLowerCase()
    const page = entry.page.toLowerCase()
    const text = entry.text.toLowerCase()
    let score = 0
    for (const word of words) {
      const points = (heading.includes(word) ? 6 : 0) + (page.includes(word) ? 4 : 0) + (text.includes(word) ? 1 : 0)
      if (!points) { score = 0; break }
      score += points
    }
    if (score) scored.push([score + (entry.heading ? 0 : 0.5), entry])
  }
  return scored.sort((a, b) => b[0] - a[0]).slice(0, limit).map(([, entry]) => entry)
}

/** A short passage around the first matching word, cut at word boundaries. */
export const excerpt = (text: string, query: string, size = 150) => {
  const word = query.toLowerCase().split(/\s+/).find(Boolean) ?? ''
  let start = Math.max(0, text.toLowerCase().indexOf(word) - 50)
  if (start) start = text.indexOf(' ', start) + 1 || start
  let end = Math.min(text.length, start + size)
  if (end < text.length) end = text.lastIndexOf(' ', end) > start ? text.lastIndexOf(' ', end) : end
  return (start ? '…' : '') + text.slice(start, end).trim() + (end < text.length ? '…' : '')
}

/** Search across every documentation page, from a button or ⌘K / Ctrl K. */
const Search: Stateful<{}, 'div'> = function* () {

  let open = false
  let query = ''
  let entries: Entry[] | undefined
  let failed = false
  let mac = false

  const load = () => {
    if (entries) return
    fetch('/api/docs', { signal: this.signal })
      .then(response => response.json() as Promise<Entry[]>)
      .then(data => this.next(() => entries = data))
      .catch(error => error.name === 'AbortError' || this.next(() => failed = true))
  }

  const toggle = (next: boolean) => this.next(() => {
    open = next
    if (next) load()
    else query = ''
  })

  hotkey(this, { keys: () => 'mod+k', onPress: () => toggle(!open) })

  if (typeof navigator !== 'undefined') mac = /Mac|iPhone|iPad/.test(navigator.platform)

  while (true) {
    const results = entries ? rank(entries, query) : []
    yield (
      <Dialog open={open} onOpenChange={toggle}>
        <DialogTrigger class="search-trigger" set:onpointerenter={load}>
          <Glass />
          <span>Search the docs</span>
          <kbd>{mac ? '⌘' : 'Ctrl'} K</kbd>
        </DialogTrigger>
        <DialogContent class="search-dialog">
          <DialogTitle class="visually-hidden">Search the documentation</DialogTitle>
          <DialogDescription class="visually-hidden">Type to search every page. Use the arrow keys to move and Enter to open.</DialogDescription>
          <Command filter={null} search={query} onSearchChange={value => this.next(() => query = value)} class="search-command">
            <CommandInput placeholder="Search guides and APIs…" wrapperClass="search-field" iconClass="search-field-icon" />
            <CommandList class="search-results">
              {results.map(entry => (
                <CommandItem key={entry.href} value={entry.href} onSelect={() => { toggle(false); navigate(entry.href) }} class="search-result">
                  <span class="search-result-path">{entry.section} · {entry.page}</span>
                  <span class="search-result-title">{entry.heading ?? entry.page}</span>
                  <span class="search-result-text">{excerpt(entry.text, query)}</span>
                </CommandItem>
              ))}
            </CommandList>
            {query.trim() && !results.length && (
              <CommandEmpty class="search-empty">
                {failed ? 'The search index could not be loaded.' : entries ? `Nothing found for “${query.trim()}”.` : 'Loading the index…'}
              </CommandEmpty>
            )}
          </Command>
        </DialogContent>
      </Dialog>
    )
  }
}

Search.attrs = { class: 'search' }

export default Search
