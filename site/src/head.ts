import type { Head } from 'ajo-kit'

/** Shared metadata for server responses and client route changes. */
export function metadata(title: string, description: string, path: string): Head {
  return {
    title,
    meta: [
      { name: 'description', content: description },
      { property: 'og:title', content: title },
      { property: 'og:description', content: description },
      { property: 'og:type', content: 'website' },
      { property: 'og:url', content: `https://ajo.dev${path}` },
    ],
    link: [{ rel: 'canonical', href: `https://ajo.dev${path}` }],
  }
}
