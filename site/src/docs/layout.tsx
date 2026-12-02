import type { Stateful } from 'ajo'
import type { LayoutArgs } from 'ajo-kit'
import { indicator } from 'ajo-cloves'
import { locate, sections } from './nav'
import Search from './search'
import Contents from './contents'

type Data = { path: string }

/** The documentation shell stays in place between pages; only the article changes and settles in. */
const Docs: Stateful<LayoutArgs<Data>> = function* (args) {

  let path = args.data?.path ?? '/docs'
  let turn = 0
  let list: HTMLElement | null = null
  let open = false

  const mark = indicator(this, {
    target: () => list,
    of: container => container.querySelector('[aria-current="page"]'),
  })

  for (args of this) {

    const next = args.data?.path
    if (next && next !== path) {
      path = next
      turn++
      open = false
    }

    const here = locate(path)
    // The list exists only after this render reaches the DOM.
    queueMicrotask(mark.sync)

    yield (
      <div class="docs wrap">
        <aside class="docs-side" aria-label="Documentation">
          <Search />
          <button type="button" class="docs-menu" aria-expanded={open ? 'true' : 'false'} aria-controls="docs-nav" set:onclick={() => this.next(() => open = !open)}>
            <span>{here?.doc.title ?? 'Documentation'}</span>
            <span class="docs-menu-hint">{open ? 'Close' : 'All pages'}</span>
          </button>
          <Navigation path={path} open={open} list={el => list = el} />
        </aside>
        <article class="doc" data-turn={turn % 2 ? 'b' : 'a'}>
          {here && (
            <header class="doc-head">
              <p class="eyebrow">{here.section.title}</p>
              <h1 tabIndex={-1}>{here.doc.title}</h1>
              <p class="lead">{here.doc.description}</p>
            </header>
          )}
          <div class="prose">{args.children}</div>
          {here && (
            <nav class="pager" aria-label="Pagination">
              {here.previous
                ? <a class="pager-link" href={here.previous.href} rel="prev"><span>Previous</span>{here.previous.title}</a>
                : <span />}
              {here.next && <a class="pager-link next" href={here.next.href} rel="next"><span>Next</span>{here.next.title}</a>}
            </nav>
          )}
        </article>
        <Contents path={path} attr:class="docs-contents" />
      </div>
    )
  }
}

export default Docs

type NavigationArgs = { path: string; open: boolean; list: (el: HTMLElement | null) => void }

const Navigation = ({ path, open, list }: NavigationArgs) => (
  <nav class="docs-nav" id="docs-nav" data-open={open ? 'true' : undefined} aria-label="Documentation pages">
    <div class="docs-nav-list" ref={list}>
      {sections.map(section => (
        <div class="docs-nav-section" key={section.title}>
          <p class="docs-nav-title">{section.title}</p>
          <ul>
            {section.pages.map(doc => (
              <li key={doc.href}>
                <a href={doc.href} aria-current={doc.href === path ? 'page' : undefined}>{doc.title}</a>
              </li>
            ))}
          </ul>
        </div>
      ))}
    </div>
  </nav>
)
