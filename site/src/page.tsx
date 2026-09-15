import type { PageArgs } from 'ajo-kit'
import Button from 'ajo-ui-playa/button'
import type { technologies } from './content'

const trails = [
  ['Your first route', 'getting-started'],
  ['UI and components', 'ajo'],
  ['Routes and data', 'kit'],
  ['Runtime and permissions', 'engine'],
  ['Deploy and operate', 'server'],
]

export default ({ data }: PageArgs<{ technologies: typeof technologies }>) => (
  <div class="landing wrap">
    <section class="hero" aria-labelledby="welcome">
      <div class="hero-copy">
        <p class="eyebrow">A more considered web</p>
        <h1 id="welcome" tabIndex={-1}>Small pieces.<br />Complete applications.</h1>
        <p class="lead">A lightweight stack for building, running,<br class="desktop-break" /> and shipping web applications.</p>
        <div class="actions">
          <Button as="a" href="/docs" size="none" class="pill">Read the docs <span aria-hidden="true">→</span></Button>
          <a href="#platform" class="text-link">Explore the stack</a>
        </div>
        <p class="margin-note">A longer road<br />for a brighter web.</p>
      </div>
      <figure class="hero-art">
        <img src="/images/layers.webp" width="1024" height="1536" alt="Four engraved layers: interface windows, connected framework modules, an execution mechanism and server equipment." fetchpriority="high" />
        <ol class="layer-labels" aria-label="Platform layers">
          <li>Ajo</li><li>Ajo Kit</li><li>Ajo Engine</li><li>Ajo Server</li>
        </ol>
      </figure>
    </section>
    <section id="platform" class="platform" aria-label="The four layers of Ajo">
      {data?.technologies.map(tech => (
        <a class="layer" href={`/technology/${tech.slug}`} key={tech.slug}>
          <span class="layer-number">{tech.number}</span>
          <h2>{tech.name}</h2>
          <p class="layer-role">{tech.role}</p>
          <p>{tech.description}</p>
          <span class="layer-arrow" aria-hidden="true">↗</span>
        </a>
      ))}
    </section>
    <section class="journey" aria-labelledby="journey-title">
      <div class="journey-copy">
        <p class="eyebrow">Documentation</p>
        <h2 id="journey-title">From the first route<br />to your own server.</h2>
        <p>Clear, practical guides to help you build, ship,<br class="desktop-break" /> and grow with Ajo, at your own pace.</p>
        <nav class="trails" aria-label="Documentation trails">
          {trails.map(([label, slug]) => <a key={slug} href={`/docs/${slug}`}>{label}<span aria-hidden="true">→</span></a>)}
        </nav>
        <p class="margin-note">Same tools.<br />A wider tomorrow.</p>
      </div>
      <img class="journey-art" src="/images/road.webp" width="1536" height="1024" alt="An engraved woodland path winding toward a village and distant mountains." loading="lazy" />
    </section>
    <section class="ecosystem" aria-labelledby="ecosystem-title">
      <p class="eyebrow">Room to build</p>
      <h2 id="ecosystem-title">The little pieces, together.</h2>
      <p>Build your interface, connect your data, and add what your application needs.</p>
      <nav aria-label="Package guides">
        {[['Auth', 'auth'], ['Mail', 'mail'], ['Cloves', 'cloves'], ['UI', 'ui'], ['Playa', 'playa']].map(([label, slug]) => <a key={slug} href={`/docs/${slug}`}>{label}<span aria-hidden="true">↗</span></a>)}
      </nav>
    </section>
  </div>
)
