import type { Stateful } from 'ajo'

type Watch = { read: () => number; increment: () => void; rendered: number }

/** The inspector can read and change count without resuming the counter. */
const Inspector: Stateful<Watch> = function* () {
  for (const { read, increment, rendered } of this) yield (
    <>
      <span class="sample-label">Local variable</span>
      <output aria-label="Current count" data-changed={read() !== rendered}>{read()}</output>
      <button type="button" set:onclick={() => this.next(increment)}>count += 1</button>
    </>
  )
}

const Counter: Stateful = function* () {
  let count = 0
  let renders = 0
  while (true) yield (
    <figure class="experiment" aria-labelledby="update">
      <div class="readouts">
        <Inspector read={() => count} increment={() => count++} rendered={count} />
        <div>
          <span class="sample-label">On screen</span>
          <output aria-label="Rendered count">{count}</output>
          <button type="button" set:onclick={() => this.next()}>this.next()</button>
        </div>
      </div>
      <figcaption class="experiment-bar">
        <span>Render #{++renders}</span>
        <button type="button" class="reset" set:onclick={() => this.next(() => { count = 0; renders = 0 })}>Reset</button>
      </figcaption>
    </figure>
  )
}

export default Counter
