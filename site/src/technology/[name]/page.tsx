import type { PageArgs } from 'ajo-kit'
import Button from 'ajo-ui-playa/button'
import type { technologies } from '../../content'
import Code from '../../components/code'

type Technology = typeof technologies[number]

export default ({ data }: PageArgs<{ tech: Technology; technologies: Technology[] }>) => data && (
  <div class="technology wrap">
    <nav class="technology-nav" aria-label="Technologies">
      {data.technologies.map(tech => <a key={tech.slug} href={`/technology/${tech.slug}`} aria-current={tech.slug === data.tech.slug ? 'page' : undefined}>{tech.name}</a>)}
    </nav>
    <div class="technology-intro">
      <div>
        <p class="eyebrow">{data.tech.number} / {data.tech.role}</p>
        <h1 tabIndex={-1}>{data.tech.name}</h1>
        <p class="lead">{data.tech.description}</p>
        <p class="technology-detail">{data.tech.detail}</p>
        <div class="actions">
          <Button as="a" href={`/docs/${data.tech.slug}`} size="none" class="pill">Read the guide <span aria-hidden="true">→</span></Button>
          <a class="text-link" href={data.tech.source}>View source <span aria-hidden="true">↗</span></a>
        </div>
      </div>
      <div class="technology-code"><Code label={data.tech.slug === 'ajo' || data.tech.slug === 'kit' ? 'An example' : 'Terminal'} text={data.tech.code} /></div>
    </div>
    <section class="features" aria-label={`${data.tech.name} capabilities`}>
      {data.tech.features.map((feature, i) => <div key={feature}><span class="eyebrow">0{i + 1}</span><h2>{feature}</h2></div>)}
    </section>
    <section class="next-layer">
      <p class="eyebrow">Part of the whole</p><h2>{data.tech.next}</h2>
      <a class="text-link" href="/#platform">Explore the platform <span aria-hidden="true">→</span></a>
    </section>
  </div>
)
