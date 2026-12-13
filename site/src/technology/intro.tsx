import { Arrow, LayerIcon } from '../components/icons'
import Living from '../components/living'
import type { Section } from '../docs/nav'

export default ({ section: { tech, pages } }: { section: Section }) => {
  const start = tech.slug === 'ajo' ? { title: 'Install Ajo', href: '#install' } : pages[1]
  return (
    <header class="tech-hero">
      <div class="tech-hero-copy">
        <p class="eyebrow"><LayerIcon name={tech.slug} /> {tech.role}</p>
        <h1 id="guide-title" tabIndex={-1}>{tech.name}</h1>
        <p class="lead">{tech.summary}</p>
        <a class="link" href={start.href}>{start.title} <Arrow /></a>
      </div>
      <Living name={tech.slug} label={tech.name} alt={tech.alt} mode="loop" class="tech-art" />
    </header>
  )
}
