import type { Children, Stateful } from 'ajo'
import type { LayoutArgs } from 'ajo-kit'
import { Logo } from './components/logo'
import { Close, GitHub, Menu } from './components/icons'
import { Art } from './components/art'
import { Dialog, DialogClose, DialogContent, DialogTitle, DialogTrigger } from 'ajo-ui/dialog'
import Search from './docs/search'
import { technologies } from './platform'
import ThemeToggle from './components/theme'
import { github, repository } from './site'
import { backdrop } from './cloves'

/** The root layout receives `loading` during client navigation and keeps the previous page on screen. */
export const pending = true

type Data = { path: string }

const links = technologies.map(tech => [tech.docs, tech.name.replace(/^Ajo /, '')])

const current = (path: string, href: string) => path === href || path.startsWith(href + '/')

/** Documentation pages animate inside their own layout, so the shell stays still between them. */
const scene = (path: string) => path.startsWith('/technology/') ? '/technology' : path

/** Pages that open on a painted wall, which the header floats over. */
const walled = (path: string) => path === '/'

const Layout: Stateful<LayoutArgs<Data>> = function* (args) {

  let children: Children = args.children
  let path = args.data?.path ?? '/'
  let turn = 0
  let hash = ''
  let menu = false
  let header: HTMLElement | null = null

  const under = backdrop(this, { target: () => header, wall: () => walled(path) })

  for (args of this) {

    if (!args.loading) {
      const next = args.data?.path ?? path
      if (next !== path) menu = false
      if (scene(next) !== scene(path)) turn++
      if (typeof document !== 'undefined' && (next !== path || hash !== location.hash)) {
        const changed = next !== path
        hash = location.hash
        queueMicrotask(() => {
          const heading = document.getElementById(hash.slice(1))?.querySelector<HTMLElement>('.anchor')
          const target = heading ?? (changed ? document.querySelector<HTMLElement>('main h1') : null)
          target?.focus({ preventScroll: true })
        })
      }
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
              <Search />
              <a class="icon-button" href={repository} aria-label="Ajo on GitHub"><GitHub /></a>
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
    <p class="eyebrow">{status === 404 ? 'Error 404' : 'Request failed'}</p>
    <h1 tabIndex={-1}>{status === 404 ? 'Page not found.' : 'This page could not be loaded.'}</h1>
    <p>{status === 404 ? 'Check the address or search the documentation.' : 'Please try again in a moment.'}</p>
    <div class="actions">
      <a class="button button-gold" href="/technology/kit/start">Quick start</a>
      <a class="button button-ghost" href="/">Back home</a>
    </div>
  </section>
)

const Footer = () => (
  <footer class="site-footer">
    <div class="wrap site-footer-inner">
      <div class="footer-brand">
        <Logo id="footer-logo" />
        <p>Small pieces, one web stack.</p>
      </div>
      <nav aria-label="Footer">
        <div>
          <p class="eyebrow">Learn</p>
          <a href="/technology/kit/start">Quick start</a>
          <a href="/technology/ajo/components">Components</a>
          <a href="/technology/server/start">Deploy an app</a>
        </div>
        <div>
          <p class="eyebrow">Platform</p>
          {technologies.map(tech => <a key={tech.slug} href={tech.docs}>{tech.name}</a>)}
        </div>
        <div>
          <p class="eyebrow">Source</p>
          <a href={repository}>{repository.slice(github.length + 1)}</a>
        </div>
      </nav>
    </div>
    <p class="wrap footer-note">ISC licensed. Built with Ajo and Ajo Kit.</p>
  </footer>
)
