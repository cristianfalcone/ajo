import type { Stateful } from 'ajo'
import { highlight, type Language } from './highlight'
import { Check, Copy } from './icons'

type Args = {
  code: string
  lang?: Language
  /** A file name or short caption shown above the code. */
  title?: string
}

/** Highlighted, keyboard-scrollable code with a copy action. */
const Code: Stateful<Args, 'figure'> = function* () {

  let copied: string | null = null
  let timer: ReturnType<typeof setTimeout> | undefined

  this.signal.addEventListener('abort', () => clearTimeout(timer))

  const copy = async (code: string) => {
    try {
      await navigator.clipboard.writeText(code)
      clearTimeout(timer)
      this.next(() => copied = code)
      timer = setTimeout(() => this.next(() => copied = null), 1800)
    } catch {
      this.next(() => copied = null)
    }
  }

  for (const { code, lang = 'tsx', title } of this) {
    const done = copied === code
    yield (
      <>
        <figcaption class="code-head">
          <span class="code-title">{title ?? label[lang]}</span>
          <button type="button" class="code-copy" aria-label={done ? 'Copied' : `Copy ${title ?? 'code'}`} set:onclick={() => void copy(code)}>
            {done ? <Check /> : <Copy />}
            <span aria-live="polite">{done ? 'Copied' : 'Copy'}</span>
          </button>
        </figcaption>
        {/* Tokens are positional and static per snippet, so they reconcile in place without keys. */}
        <pre tabIndex={0} data-lang={lang}><code>{highlight(code.trim(), lang).map(([kind, text]) => kind ? <span class={kind}>{text}</span> : text)}</code></pre>
      </>
    )
  }
}

const label: Record<Language, string> = {
  tsx: 'TSX', ts: 'TypeScript', js: 'JavaScript', json: 'JSON', sh: 'Terminal', html: 'HTML', css: 'CSS', text: 'Text',
}

Code.is = 'figure'
Code.attrs = { class: 'code' }

export default Code
