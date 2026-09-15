import type { Stateful } from 'ajo'
import Button from 'ajo-ui-playa/button'

type Args = { label: string; text: string }

/** Readable, keyboard-scrollable code with an explicit clipboard action. */
const Code: Stateful<Args> = function* () {
  let feedback = ''
  let copied = ''
  const copy = async (text: string) => {
    try {
      await navigator.clipboard.writeText(text)
      this.next(() => { feedback = 'Copied'; copied = text })
    } catch {
      this.next(() => { feedback = 'Select the code below to copy it.'; copied = text })
    }
  }
  for (const { label, text } of this) yield (
    <div class="code-block">
      <div class="code-caption">
        <span>{label}</span>
        <Button type="button" variant="ghost" size="sm" class="copy-button" aria-label={`Copy ${label}`} set:onclick={() => void copy(text)}>Copy</Button>
      </div>
      <pre tabIndex={0} aria-label={label}><code>{text}</code></pre>
      <span class="copy-status" role="status">{copied === text ? feedback : ''}</span>
    </div>
  )
}

export default Code
