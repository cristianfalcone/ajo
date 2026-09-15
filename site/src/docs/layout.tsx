import type { LayoutArgs } from 'ajo-kit'
import type { Document } from '../content'

type Data = { documents: Document[]; path: string }

const Navigation = ({ data }: { data?: Data }) => (
  <nav aria-label="Documentation">
    <a href="/docs" class="docs-overview" aria-current={data?.path === '/docs' ? 'page' : undefined}>All guides</a>
    {[...new Set(data?.documents.map(doc => doc.category))].map(category => (
      <div class="docs-category" key={category}>
        <p>{category}</p>
        {data?.documents.filter(doc => doc.category === category).map(doc => (
          <a key={doc.slug} href={`/docs/${doc.slug}`} aria-current={data.path === `/docs/${doc.slug}` ? 'page' : undefined}>{doc.title}</a>
        ))}
      </div>
    ))}
  </nav>
)

export default ({ children, data }: LayoutArgs<Data>) => (
  <div class="docs-shell wrap">
    <aside class="docs-sidebar">
      <div class="desktop-docs"><p class="sidebar-heading">In the documentation</p><Navigation data={data} /></div>
      <details class="mobile-docs">
        <summary>In the documentation <span aria-hidden="true">⌄</span></summary>
        <Navigation data={data} />
      </details>
    </aside>
    <div class="docs-body">{children}</div>
  </div>
)
