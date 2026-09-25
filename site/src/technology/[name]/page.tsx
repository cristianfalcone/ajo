import type { PageArgs } from 'ajo-kit'
import { Art, Dune } from '../../components/art'
import Code from '../../components/code'
import Living from '../../components/living'
import { alive } from '../../living/cloves'
import { packages, technologies, type Slug } from '../../platform'

/** One template for the four chapters, so moving between them updates the page in place. */
export default ({ data }: PageArgs<{ slug: Slug }>) => {
  const index = technologies.findIndex(item => item.slug === data?.slug)
  const tech = technologies[index]
  if (!tech) return null
  const previous = technologies[index - 1]
  const next = technologies[index + 1]
  return (
    <article class="technology">
      <header class="tech-hero" data-wall>
        <div class="wrap tech-hero-grid">
          <div class="tech-hero-copy">
            <p class="eyebrow">Chapter {tech.chapter} · {tech.role}</p>
            <h1 tabIndex={-1}>{tech.name}</h1>
            <p class="tech-title"><em class="gilt">{tech.title}</em></p>
            <p class="lead">{tech.summary}</p>
            <div class="actions">
              <a class="button button-gold" href={tech.docs}>Read the docs</a>
              <a class="button button-ghost" href={tech.source}>Source on GitHub</a>
            </div>
          </div>
          {alive(tech.art)
            ? <Living name={tech.art} alt={tech.alt} eager mode="loop" class="tech-art" />
            : <Art name={tech.art} alt={tech.alt} eager class="art tech-art" />}
        </div>
        <Dune />
      </header>

      <section class="wrap tech-features" aria-labelledby="features-title">
        <h2 id="features-title" class="visually-hidden">What {tech.name} gives you</h2>
        <ul>
          {tech.features.map(([title, text, href]) => (
            <li key={title}>
              <a href={href}>
                <span class="tech-feature-title">{title}</span>
                <span class="tech-feature-text">{text}</span>
              </a>
            </li>
          ))}
        </ul>
      </section>

      <section class="wrap tech-example" aria-labelledby="example-title">
        <div class="tech-example-copy">
          <p class="eyebrow">In practice</p>
          <h2 id="example-title">{tech.example.title}</h2>
          <p class="status"><span>Status</span> {tech.status}</p>
          <ul class="tech-packages">
            {packages.filter(item => tech.packages.includes(item.name)).map(item => (
              <li key={item.name}>
                <a href={item.docs}><code>{item.name}</code> <span>{item.version}</span></a>
                <p>{item.summary}</p>
              </li>
            ))}
          </ul>
        </div>
        <Code code={tech.example.code} lang={tech.example.lang} title={tech.example.title} />
      </section>

      <nav class="wrap tech-turn" aria-label="Chapters">
        {previous ? (
          <a href={`/technology/${previous.slug}`} class="tech-turn-link" rel="prev">
            <Art name={previous.art} class="art" />
            <span><small>Chapter {previous.chapter}</small>{previous.name}</span>
          </a>
        ) : <a href="/" class="tech-turn-link"><span><small>The beginning</small>Home</span></a>}
        {next ? (
          <a href={`/technology/${next.slug}`} class="tech-turn-link next" rel="next">
            <span><small>Chapter {next.chapter}</small>{next.name}</span>
            <Art name={next.art} class="art" />
          </a>
        ) : <a href="/docs/start" class="tech-turn-link next"><span><small>Begin building</small>Quick start</span></a>}
      </nav>
    </article>
  )
}
