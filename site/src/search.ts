import type { Document } from './content'

/** Matches every search word against public guide text; an empty query returns all. */
export function search(documents: Document[], query: string): Document[] {
  const terms = query.trim().toLowerCase().split(/\s+/).filter(Boolean)
  return documents.filter(document => terms.every(term => document.search.includes(term)))
}
