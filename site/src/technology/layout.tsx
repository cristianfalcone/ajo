import type { Stateful } from 'ajo'
import type { LayoutArgs } from 'ajo-kit'
import { dismiss, indicator } from 'ajo-cloves'
import { GitHub } from '../components/icons'
import Contents from '../docs/contents'
import { locate, type Doc, type Section } from '../docs/nav'
import { packages } from '../platform'
import Intro from './intro'

/** Keep the navigation in place when the reader changes pages. */
const Guide: Stateful<LayoutArgs<{ path: string }>> = function* (args) {
  let path = args.data?.path
  let turn = 0

  for (args of this) {
    if (args.data && args.data.path !== path) {
      path = args.data.path
      turn++
    }
    const here = path && locate(path)
    if (!here) {
      yield null
      continue
    }
    const { doc, section, previous, next } = here
    const { tech } = section
    const intro = doc.href === tech.docs
    yield (
      <div class="docs wrap">
        <Navigation section={section} doc={doc} />
        {intro && <Intro section={section} />}
        <article class="doc" aria-labelledby="guide-title" data-turn={turn % 2 ? 'b' : 'a'}>
          {!intro && (
            <header class="doc-head">
              <a class="eyebrow" href={tech.docs}>{tech.name}</a>
              <h1 id="guide-title" tabIndex={-1}>{doc.title}</h1>
              <p class="lead">{doc.description}</p>
            </header>
          )}
          <div class="prose">{args.children}</div>
          <nav class="pager" aria-label="Pagination">
            {previous && <a class="pager-link" href={previous.href} rel="prev"><span>Previous</span>{previous.title}</a>}
            {next && <a class="pager-link next" href={next.href} rel="next"><span>Next</span>{next.title}</a>}
          </nav>
        </article>
      </div>
    )
  }
}

export default Guide

type Menu = 'topics' | 'contents'

/** Both indexes stay visible on wide screens and share one disclosure at smaller sizes. */
const Navigation: Stateful<{ section: Section; doc: Doc }> = function* () {
  let open: Menu | undefined
  let trigger: HTMLButtonElement | null = null
  let list: HTMLElement | null = null
  let current: Doc | undefined

  const mark = indicator(this, {
    target: () => list,
    of: container => container.querySelector('[aria-current="page"]'),
  })
  const close = () => { if (open) this.next(() => open = undefined) }
  dismiss(this, {
    active: () => !!open,
    outside: true,
    onDismiss: event => {
      close()
      if (event.type === 'keydown') trigger?.focus()
    },
  })

  const button = (menu: Menu, title: string) => (
    <button type="button" class={menu === 'topics' ? 'docs-menu' : 'docs-jump'}
      aria-expanded={open === menu ? 'true' : 'false'} aria-controls={menu === 'topics' ? 'docs-nav' : 'docs-contents'}
      set:onclick={event => {
        trigger = event.currentTarget as HTMLButtonElement
        this.next(() => open = open === menu ? undefined : menu)
      }}>
      {title}
      <svg width="16" height="16" viewBox="0 0 16 16" aria-hidden="true">
        <path d="m4 6 4 4 4-4" fill="none" stroke="currentColor" stroke-width="1.5" />
      </svg>
    </button>
  )

  for (const { section: { tech, pages }, doc } of this) {
    if (current !== doc) open = undefined
    current = doc
    const main = packages.find(item => item.name === tech.packages[0])!
    const groups = [
      { title: '', items: pages.filter(item => !item.href.includes('/packages/')) },
      { title: 'Packages', items: pages.filter(item => item.href.includes('/packages/')) },
    ]
    queueMicrotask(mark.sync)
    yield (
      <>
        <div class="guide-switch" data-open={open}>
          {button('topics', tech.name)}
          {button('contents', 'On this page')}
        </div>
        <aside class="docs-side" aria-label={`${tech.name} guide`}>
          <nav class="docs-nav" id="docs-nav" aria-label={`${tech.name} topics`}>
            <div class="docs-nav-list" ref={el => list = el}>
              <p class="guide-name">{tech.name} <span>v{main.version}</span></p>
              {groups.map(({ title, items }) => items.length > 0 && (
                <div class="docs-nav-section" key={title}>
                  {title && <p class="docs-nav-title">{title}</p>}
                  <ul>
                    {items.map(item => (
                      <li key={item.href}>
                        <a href={item.href} aria-current={item === doc ? 'page' : undefined} set:onclick={close}>{item.title}</a>
                      </li>
                    ))}
                  </ul>
                </div>
              ))}
            </div>
            <a class="guide-source" href={tech.source}><GitHub /> View source</a>
            <p class="guide-status">{tech.status}</p>
          </nav>
        </aside>
        <Contents path={doc.href} attr:id="docs-contents" attr:class="docs-contents" set:onclick={close} />
      </>
    )
  }
}

Navigation.attrs = { class: 'guide-nav' }
