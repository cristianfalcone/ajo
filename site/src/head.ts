import type { Head } from 'ajo-kit'

/** The public site's origin. */
export const origin = 'https://ajo.dev'

/** What Ajo is, in one sentence: the home page description and the llms.txt summary. */
export const summary = 'Your own web stack, from browser components to a server you control: Ajo for UI with JavaScript generators, Kit for full-stack apps, Engine for tiny sealed runtimes, and Server to host them.'

/** Shared metadata for server responses and client route changes. */
export function metadata(title: string, description: string, path: string): Head {
  const url = origin + (path === '/' ? '/' : path.replace(/\/$/, ''))
  return {
    title,
    meta: [
      { name: 'description', content: description },
      { property: 'og:site_name', content: 'Ajo' },
      { property: 'og:title', content: title },
      { property: 'og:description', content: description },
      { property: 'og:type', content: 'website' },
      { property: 'og:url', content: url },
      { property: 'og:image', content: `${origin}/og.jpg` },
      { property: 'og:image:width', content: '1200' },
      { property: 'og:image:height', content: '630' },
      { property: 'og:image:alt', content: 'The Ajo mark as a waving character beside the words “Small pieces, a whole application.”' },
      { name: 'twitter:card', content: 'summary_large_image' },
    ],
    link: [{ rel: 'canonical', href: url }],
  }
}
