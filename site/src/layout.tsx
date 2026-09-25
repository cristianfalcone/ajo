// Also linked from the client entry by kit({ css }) in vite.config.ts, which styles the built
// page's first paint. ajo-kit 0.3.2 skips that injection in development for packages installed
// from npm (their module ids carry a ?v= query), so the layout imports them too; the build keeps one copy.
import './styles/base.css'
import './styles/site.css'
import './styles/code.css'
import './styles/landing.css'
import './styles/docs.css'
import type { Children, Stateful } from 'ajo'
import type { LayoutArgs } from 'ajo-kit'
import { Logo } from './components/logo'
import { Close, GitHub, Menu } from './components/icons'
import { Art } from './components/art'
import { Dialog, DialogClose, DialogContent, DialogTitle, DialogTrigger } from 'ajo-ui/dialog'
import ThemeToggle from './components/theme'
import { github } from './site'
import { backdrop } from './cloves'

/** The root layout receives `loading` during client navigation and keeps the previous page on screen. */
export const pending = true

type Data = { path: string }

const links = [
  ['/docs', 'Docs'],
  ['/technology/ajo', 'Ajo'],
  ['/technology/kit', 'Kit'],
  ['/technology/engine', 'Engine'],
  ['/technology/server', 'Server'],
] as const

const current = (path: string, href: string) => path === href || path.startsWith(href + '/')

/** Documentation pages animate inside their own layout, so the shell stays still between them. */
const scene = (path: string) => path.startsWith('/docs') ? '/docs' : path

/** Pages that open on a painted wall, which the header floats over. */
const walled = (path: string) => path === '/' || path.startsWith('/technology/')

const Layout: Stateful<LayoutArgs<Data>> = function* (args) {

  let children: Children = args.children
  let path = args.data?.path ?? '/'
  let turn = 0
  let menu = false
  let header: HTMLElement | null = null

  const under = backdrop(this, { target: () => header, wall: () => walled(path) })

  for (args of this) {

    if (!args.loading) {
      const next = args.data?.path ?? path
      if (next !== path) menu = false
      if (scene(next) !== scene(path)) turn++
      if (next !== path && typeof document !== 'undefined') queueMicrotask(() => {
        document.querySelector<HTMLElement>('main h1')?.focus({ preventScroll: true })
      })
      path = next
      children = args.children
    }

    const overlaid = !args.error && walled(path)
    under.sync()

    yield (
      <>
        <a class="skip-link" href="#main">Skip to content</a>
        {args.loading && <div class="progress" role="progressbar" aria-label="Loading page" />}
        <header
          ref={el => header = el}
          class={`site-header${overlaid ? ' overlaid' : ''}`}
          data-scrolled={under.scrolled ? 'true' : undefined}
          data-over={under.wall && overlaid ? 'wall' : 'page'}
        >
          <div class="site-header-inner wrap">
            <a href="/" class="brand" aria-label="Ajo home">
              <Logo id="header-logo" />
            </a>
            <nav class="site-nav" aria-label="Main">
              {links.map(([href, label]) => (
                <a key={href} href={href} aria-current={current(path, href) ? 'page' : undefined}>{label}</a>
              ))}
            </nav>
            <div class="site-tools">
              <a class="icon-button" href={github} aria-label="Ajo on GitHub"><GitHub /></a>
              <ThemeToggle />
              <Dialog open={menu} onOpenChange={open => this.next(() => menu = open)}>
                <DialogTrigger class="icon-button menu-button" aria-label="Open menu"><Menu /></DialogTrigger>
                <DialogContent class="sheet">
                  <DialogTitle class="visually-hidden">Menu</DialogTitle>
                  <DialogClose class="icon-button sheet-close" aria-label="Close menu"><Close /></DialogClose>
                  <nav class="sheet-nav" aria-label="Main">
                    {links.map(([href, label]) => (
                      <a key={href} href={href} aria-current={current(path, href) ? 'page' : undefined}>{label}</a>
                    ))}
                  </nav>
                </DialogContent>
              </Dialog>
            </div>
          </div>
        </header>
        <main id="main" tabIndex={-1} class="scene" data-turn={turn % 2 ? 'b' : 'a'}>
          {args.error && !args.loading ? <Failure status={args.error.status} /> : children}
        </main>
        <Footer />
      </>
    )
  }
}

Layout.attrs = { class: 'site' }

export default Layout

const Failure = ({ status }: { status?: number }) => (
  <section class="failure wrap">
    <Art name="mascot-spyglass" class="art failure-art" alt="Ajo looking through a brass spyglass, searching the horizon." />
    <p class="eyebrow">{status === 404 ? 'Lost at sea' : 'A passing storm'}</p>
    <h1 tabIndex={-1}>{status === 404 ? 'This page drifted away.' : 'This page could not be loaded.'}</h1>
    <p>{status === 404 ? 'The address may have changed, or it never existed.' : 'Please try again in a moment.'} The documentation is a good place to find your bearings.</p>
    <div class="actions">
      <a class="button button-gold" href="/docs">Open the docs</a>
      <a class="button button-ghost" href="/">Back to the beginning</a>
    </div>
  </section>
)

const Footer = () => (
  <footer class="site-footer">
    <div class="wrap site-footer-inner">
      <div class="footer-brand">
        <Logo id="footer-logo" />
        <p>Small pieces for complete web applications.</p>
      </div>
      <nav aria-label="Footer">
        <div>
          <p class="eyebrow">Learn</p>
          <a href="/docs">Documentation</a>
          <a href="/docs/start">Quick start</a>
          <a href="/docs/ajo">Components</a>
        </div>
        <div>
          <p class="eyebrow">Platform</p>
          <a href="/technology/ajo">Ajo</a>
          <a href="/technology/kit">Ajo Kit</a>
          <a href="/technology/engine">Ajo Engine</a>
          <a href="/technology/server">Ajo Server</a>
        </div>
        <div>
          <p class="eyebrow">Source</p>
          <a href={`${github}/ajo`}>ajo</a>
          <a href={`${github}/ajo-kit`}>ajo-kit</a>
          <a href={`${github}/ajo-js`}>ajo-js</a>
          <a href={`${github}/ajo-server`}>ajo-server</a>
        </div>
      </nav>
    </div>
    <p class="wrap footer-note">ISC licensed. Built with Ajo and Ajo Kit.</p>
  </footer>
)
