import type { Stateful } from 'ajo'
import { dom } from 'ajo-cloves'

const sample = 'Ajo'
const hex = (value: number) => value.toString(16).padStart(2, '0')

async function digest(text: string) {
  const hash = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(text))
  return Array.from(new Uint8Array(hash), hex).join('')
}

const Integrity: Stateful = function* () {
  let text = sample
  let expected = ''
  let actual = ''
  let failed = false

  const check = (value: string) => {
    text = value
    actual = ''
    digest(value).then(hash => this.next(() => {
      if (value === sample) expected = hash
      if (value === text) actual = hash
    }), () => this.next(() => failed = true))
  }
  if (dom(this)) check(sample)

  while (true) {
    const ready = expected && actual
    const bits = ready ? [...actual].map((digit, i) =>
      (parseInt(digit, 16) ^ parseInt(expected[i], 16)).toString(2).padStart(4, '0'),
    ).join('') : '0'.repeat(256)
    const changes = bits.split('1').length - 1
    yield (
      <figure class="experiment" aria-labelledby="verify">
        {failed
          ? <output>SHA-256 is unavailable. Open the example over HTTPS or on localhost in a browser with Web Crypto.</output>
          : <>
              <div class="experiment-bar">
                {[...text].map((letter, i) => (
                  <button type="button" key={i} class="sample-byte" aria-label={`Flip case of ${sample[i]}`}
                    aria-pressed={letter === sample[i] ? 'false' : 'true'}
                    set:onclick={() => this.next(() => {
                      const flipped = String.fromCharCode(text.charCodeAt(i) ^ 32)
                      check(text.slice(0, i) + flipped + text.slice(i + 1))
                    })}>
                    {letter} <span>{hex(letter.charCodeAt(0))}</span>
                  </button>
                ))}
                <button type="button" class="reset" set:onclick={() => this.next(() => check(sample))}>Reset</button>
              </div>
              <div class="hash-bits" aria-hidden="true">
                {[...bits].map((bit, i) => <i key={i} data-changed={bit === '1'} />)}
              </div>
              <output class="sample-result" aria-live="polite">
                {ready
                  ? <>
                      <strong>{changes} of 256 hash bits changed. </strong>
                      {changes ? 'Mismatch. Engine would stop before running app code.' : 'Match. This file passes the hash check.'}
                    </>
                  : 'Computing SHA-256…'}
              </output>
              <details class="hashes">
                <summary>Compare SHA-256 hashes</summary>
                <span class="sample-label">Manifest</span>
                <code>{expected}</code>
                <span class="sample-label">Current bytes</span>
                <code>{actual}</code>
              </details>
            </>}
      </figure>
    )
  }
}

export default Integrity
