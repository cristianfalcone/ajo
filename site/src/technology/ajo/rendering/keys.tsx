import type { Stateful } from 'ajo'

/** Each editor owns its draft. A new title alone leaves that local state intact. */
const Editor: Stateful<{ title: string }, 'label'> = function* (args) {
  let draft = args.title === 'Beach' ? 'Check tides' : ''
  for (const { title } of this) yield (
    <>
      <span>{title}</span>
      <input type="text" autocomplete="off" placeholder="Add a draft" set:value={draft}
        set:oninput={event => draft = (event.currentTarget as HTMLInputElement).value} />
    </>
  )
}

Editor.is = 'label'

const Keys: Stateful = function* () {
  let swapped = false
  let run = 0
  while (true) {
    const titles = swapped ? ['Garden', 'Beach'] : ['Beach', 'Garden']
    yield (
      <figure class="experiment" aria-labelledby="keys">
        <div class="drafts" key={run}>
          {[false, true].map(keyed => (
            <fieldset key={String(keyed)}>
              <legend>{keyed ? 'With a key' : 'Without a key'}</legend>
              {titles.map(title => <Editor title={title} key={keyed ? title : undefined} />)}
            </fieldset>
          ))}
        </div>
        <div class="experiment-bar">
          <button type="button" set:onclick={() => this.next(() => swapped = !swapped)}>Swap rows</button>
          <button type="button" class="reset" set:onclick={() => this.next(() => { swapped = false; run++ })}>Reset</button>
        </div>
        <output class="sample-result">
          {swapped
            ? 'Without a key the first draft stays in row one. With a key it follows Beach.'
            : 'Each row owns its draft. Try editing the text before you swap.'}
        </output>
      </figure>
    )
  }
}

export default Keys
