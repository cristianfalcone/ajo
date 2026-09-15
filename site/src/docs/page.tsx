import type { Stateful } from 'ajo'
import type { PageArgs } from 'ajo-kit'
import type { Document } from '../content'
import { search } from '../search'

const Documentation: Stateful<PageArgs<{ documents: Document[] }>> = function* () {
  let query = ''
  for (const { data } of this) {
    const documents = data?.documents ?? []
    const results = search(documents, query)
    yield (
      <>
        <header class="docs-intro">
          <p class="eyebrow">A path for every layer</p>
          <h1 tabIndex={-1}>Make something<br /><em>of your own.</em></h1>
          <p class="lead">Start with a page. Follow the pieces as far as you need.</p>
        </header>
        <div class="search-box" role="search">
          <label for="guide-search">Search the guides</label>
          <div class="search-field"><span aria-hidden="true">⌕</span><input id="guide-search" type="search" placeholder="Try “routes”, “SQLite” or “deploy”…" autocomplete="off" set:value={query} set:oninput={event => this.next(() => query = (event.target as HTMLInputElement).value)} /></div>
          <p role="status" class="search-count">{query.trim() ? `${results.length} ${results.length === 1 ? 'guide' : 'guides'} found` : `${documents.length} guides. One connected stack.`}</p>
        </div>
        {results.length ? <div class="guide-grid">{results.map(doc => (
          <a class="guide-card" key={doc.slug} href={`/docs/${doc.slug}`}>
            <span class="eyebrow">{doc.category}</span><h2>{doc.title}</h2><p>{doc.description}</p><span class="guide-arrow" aria-hidden="true">→</span>
          </a>
        ))}</div> : <div class="search-empty"><h2>No paths found.</h2><p>Try a different word, such as “components” or “server”.</p><button type="button" class="text-link" set:onclick={() => this.next(() => query = '')}>Show all guides →</button></div>}
      </>
    )
  }
}

export default Documentation
