import type { Stateful } from 'ajo'

export const Lanterns: Stateful = function* () {

  let lit = 0

  const light = () => this.next(() => lit = lit === 5 ? 0 : lit + 1)

  while (true) yield (
    <>
      <p>{lit} of 5 lanterns lit</p>
      <div class="lanterns">
        {[1, 2, 3, 4, 5].map(n => <span key={n} class={n <= lit ? 'lit' : ''} />)}
      </div>
      <button set:onclick={light}>{lit === 5 ? 'Start over' : 'Light one'}</button>
    </>
  )
}
