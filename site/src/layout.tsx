import 'virtual:uno.css'
import './styles.css'
import type { Stateful } from 'ajo'
import type { LayoutArgs } from 'ajo-kit'
import Button from 'ajo-ui-playa/button'

const Layout: Stateful<LayoutArgs<{ path: string }>> = function* () {
  let previous: string | undefined
  for (const { children, data, error } of this) {
    const path = data?.path ?? '/'
    if (previous !== undefined && previous !== path) queueMicrotask(() => {
      document.querySelector<HTMLElement>('#main h1')?.focus({ preventScroll: true })
    })
    previous = path
    yield (
      <>
        <a class="skip-link" href="#main">Skip to content</a>
        <header class="header wrap">
          <a href="/" class="wordmark" aria-label="Ajo home">ajo</a>
          <nav class="navigation" aria-label="Main navigation">
            <a href="/#platform">Platform</a>
            <a href="/technology/ajo" aria-current={path.startsWith('/technology/') ? 'true' : undefined}>Technologies</a>
            <a href="/docs" aria-current={path.startsWith('/docs') ? 'true' : undefined}>Docs</a>
            <a href="https://github.com/cristianfalcone/ajo" class="github-link">GitHub <span aria-hidden="true">↗</span></a>
          </nav>
        </header>
        <main id="main" tabIndex={-1}>
          {error ? (
            <section class="failure wrap">
              <p class="eyebrow">A little off the path</p>
              <h1 tabIndex={-1}>{error.status === 404 ? 'Page not found.' : 'This page couldn’t be loaded.'}</h1>
              <p>Find your next step in the documentation, or return to the beginning.</p>
              <Button as="a" href="/docs" size="none" class="pill">Explore the docs <span aria-hidden="true">→</span></Button>
            </section>
          ) : children}
        </main>
        <footer class="footer wrap">
          <a href="/" class="wordmark" aria-label="Ajo home">ajo</a>
          <p>Small tools. A wider horizon.</p>
          <nav aria-label="Footer navigation">
            <a href="/docs/getting-started">Get started</a>
            <a href="https://github.com/cristianfalcone/ajo-server/blob/main/docs/roadmap.md">Roadmap <span aria-hidden="true">↗</span></a>
            <a href="https://github.com/cristianfalcone">GitHub <span aria-hidden="true">↗</span></a>
          </nav>
        </footer>
      </>
    )
  }
}

export default Layout
