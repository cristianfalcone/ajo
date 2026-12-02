import type { Host } from 'ajo'

/** The keyed loader clove from LLMs.md, verbatim, so its tests run the documented code. */
export const loader = <T,>(host: Host) => {

  let key: string | undefined

  const q = {
    data: null as T | null, error: null as Error | null, loading: false,
    load(url: string) {
      if (url == key) return // per-render no-op: rule 5
      key = url
      q.loading = true
      q.data = q.error = null
      if (typeof document == 'undefined' || host.nodeType != 1) return // SSR: no fetch, keep the loading shape
      fetch(url, { signal: host.signal })
        .then(r => r.json())
        .then(d => url == key && host.next(() => { q.data = d; q.loading = false })) // a stale response never lands
        .catch(e => e.name == 'AbortError' || url != key || host.next(() => { q.error = e; q.loading = false }))
    },
  }

  return q
}
