import type { PageArgs } from 'ajo-kit'
import type { Guide } from '../../content'
import Code from '../../components/code'

export default ({ data }: PageArgs<{ guide: Guide }>) => data && (
  <article class="guide">
    <header class="guide-heading">
      <p class="eyebrow">{data.guide.category}</p>
      <h1 tabIndex={-1}>{data.guide.title}</h1>
      <p class="lead">{data.guide.description}</p>
    </header>
    <nav class="contents" aria-label="On this page">
      <p class="eyebrow">On this page</p>
      {data.guide.sections.map(section => <a href={`#${section.id}`} key={section.id}>{section.title}</a>)}
    </nav>
    {data.guide.sections.map(section => <section key={section.id} id={section.id} class="guide-section">
      <h2><a href={`#${section.id}`}>{section.title}</a></h2>
      {section.paragraphs.map(paragraph => <p key={paragraph}>{paragraph}</p>)}
      {section.code && <Code label={section.code.label} text={section.code.text} />}
      {section.links && <nav class="related" aria-label={`More about ${section.title}`}>{section.links.map(link => <a key={link.href} href={link.href}>{link.label} <span aria-hidden="true">↗</span></a>)}</nav>}
    </section>)}
    <div class="guide-source"><span>Keep exploring</span><a href={data.guide.source}>Full reference on GitHub <span aria-hidden="true">↗</span></a><a href="/docs">All guides <span aria-hidden="true">→</span></a></div>
  </article>
)
