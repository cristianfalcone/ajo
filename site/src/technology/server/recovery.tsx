import type { Stateful } from 'ajo'

const states = {
  start: ['v1 running', 'Version 2 adds a color column to the notes table during startup.'],
  checking: ['v2 starting', 'The migration finished. Does v2 respond to the HTTP check?'],
  restoring: ['v1 restarting', 'The deploy failed. The host tries the previous image. Does v1 respond?'],
  deployed: ['v2 running', 'Deploy succeeded. The new app can use the color column.'],
  restored: ['v1 running', 'Deploy failed. The previous image is serving requests again. The new column stays.'],
  failed: ['Unavailable', 'Both versions failed to respond. Inspect the host logs and the applied migration before retrying.'],
}

const advance = {
  start: 'checking', checking: 'deployed', restoring: 'restored',
  deployed: 'start', restored: 'start', failed: 'start',
} as const

const Recovery: Stateful = function* () {
  const simulation: { step: keyof typeof states } = { step: 'start' }
  let primary: HTMLButtonElement | null = null
  const go = (next: keyof typeof states) => {
    this.next(() => simulation.step = next)
    primary?.focus({ preventScroll: true })
  }

  while (true) {
    const { step } = simulation
    const [image, message] = states[step]
    const checking = step === 'checking'
    const waiting = checking || step === 'restoring'
    yield (
      <figure class="experiment" aria-labelledby="rollback">
        <figcaption class="sample-label">Local simulation</figcaption>
        <div class="release" aria-live="polite" aria-atomic="true">
          <div>
            <span class="sample-label">App image</span>
            <strong>{image}</strong>
          </div>
          <div>
            <span class="sample-label">SQLite columns</span>
            <strong>id, text{step !== 'start' && <span class="column">, color</span>}</strong>
          </div>
          <span class="sample-result">{message}</span>
        </div>
        <div class="experiment-bar">
          <button type="button" ref={el => primary = el}
            set:onclick={() => go(advance[step])}>
            {step === 'start' ? 'Simulate deploy' : waiting ? 'Responds' : 'Reset'}
          </button>
          {waiting && <>
            <button type="button" set:onclick={() => go(checking ? 'restoring' : 'failed')}>No response</button>
            <button type="button" class="reset" set:onclick={() => go('start')}>Reset</button>
          </>}
        </div>
      </figure>
    )
  }
}

export default Recovery
