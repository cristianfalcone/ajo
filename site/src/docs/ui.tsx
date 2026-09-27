import type { Stateless, WithChildren } from 'ajo'

export { default as Code } from '../components/code'

type Heading = WithChildren<{ id: string }>

/** A section heading with its own link; the id feeds "On this page" and search. */
export const H2: Stateless<Heading> = ({ id, children }) => (
  <h2 id={id}><a class="anchor" href={`#${id}`}>{children}</a></h2>
)

export const H3: Stateless<Heading> = ({ id, children }) => (
  <h3 id={id}><a class="anchor" href={`#${id}`}>{children}</a></h3>
)

type NoteArgs = WithChildren<{ kind?: 'note' | 'tip' | 'caution'; title?: string }>

const titles = { note: 'Note', tip: 'Tip', caution: 'Caution' }

/** A calm aside. Use caution for limits and security boundaries. */
export const Note: Stateless<NoteArgs> = ({ kind = 'note', title, children }) => (
  <aside class={`note note-${kind}`} role="note">
    <p class="note-title">{title ?? titles[kind]}</p>
    <div class="note-body">{children}</div>
  </aside>
)

type TableArgs = { head: string[]; rows: unknown[][] }

/** A reference table; cells may hold code or links. */
export const Table: Stateless<TableArgs> = ({ head, rows }) => (
  <div class="table" tabIndex={0} role="region" aria-label={head.join(', ')}>
    <table>
      <thead><tr>{head.map(cell => <th key={cell} scope="col">{cell}</th>)}</tr></thead>
      <tbody>
        {rows.map((row, index) => (
          <tr key={index}>{row.map((cell, column) => <td key={column}>{cell}</td>)}</tr>
        ))}
      </tbody>
    </table>
  </div>
)

type CardsArgs = { items: [href: string, title: string, text: string][] }

/** Where to go next. */
export const Cards: Stateless<CardsArgs> = ({ items }) => (
  <ul class="cards">
    {items.map(([href, title, text]) => (
      <li key={href}>
        <a href={href}>
          <span class="card-title">{title}</span>
          <span class="card-text">{text}</span>
        </a>
      </li>
    ))}
  </ul>
)

/** Numbered steps; each child is one step. */
export const Steps: Stateless<WithChildren> = ({ children }) => <ol class="steps">{children}</ol>

/** Names a GitHub document by its repository and path, or an npm package by its name, so the label cannot drift from the link. */
const label = (href: string) => {
  const url = new URL(href)
  if (url.hostname === 'www.npmjs.com') return `${url.pathname.slice('/package/'.length)} on npm`
  const [, , repo, , , ...path] = url.pathname.split('/')
  return `${repo} ${path.join('/')}${url.hash}`
}

/** Links to the full reference a guide leaves out: a README in a public repository, or a package's README on npm. */
export const Source: Stateless<{ href: string | string[] }> = ({ href }) => (
  <p class="source">Full reference: {[href].flat().map((link, index) => [index > 0 && ', ', <a key={link} href={link}>{label(link)}</a>])}</p>
)
