import type { Stateful } from 'ajo'
import { timer } from 'ajo-cloves'
import { Check, Copy } from './icons'

/** A copyable install command, set like a small brass plate. */
const Install: Stateful<{ command: string }, 'span'> = function* () {

  let copied = false

  const reset = timer(this)

  for (const { command } of this) yield (
    <button type="button" class="install" aria-label={copied ? 'Copied' : `Copy “${command}”`} set:onclick={() => {
      navigator.clipboard.writeText(command).then(() => {
        this.next(() => copied = true)
        reset.start(1800, () => this.next(() => copied = false))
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
