import type { Stateful } from 'ajo'
import { Check, Copy } from './icons'

/** A copyable install command, set like a small brass plate. */
const Install: Stateful<{ command: string }, 'span'> = function* () {

  let copied = false
  let timer: ReturnType<typeof setTimeout> | undefined

  this.signal.addEventListener('abort', () => clearTimeout(timer))

  for (const { command } of this) yield (
    <button type="button" class="install" aria-label={copied ? 'Copied' : `Copy “${command}”`} set:onclick={() => {
      navigator.clipboard.writeText(command).then(() => {
        clearTimeout(timer)
        this.next(() => copied = true)
        timer = setTimeout(() => this.next(() => copied = false), 1800)
      }, () => {})
    }}>
      <span class="install-prompt" aria-hidden="true">$</span>
      <code>{command}</code>
      {copied ? <Check /> : <Copy />}
    </button>
  )
}

Install.is = 'span'
Install.attrs = { class: 'contents' }

export default Install
