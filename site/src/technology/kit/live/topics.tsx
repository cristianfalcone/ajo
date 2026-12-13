import type { Stateful } from 'ajo'

const tabs = [
  { page: 'All notes', topic: 'notes' },
  { page: 'Note 42', topic: 'notes:42' },
  { page: 'Note 7', topic: 'notes:7' },
]

const choices = [['notes'], ['notes:42'], ['notes', 'notes:42']]

const Topics: Stateful = function* () {
  let sent = choices[1]
  while (true) yield (
    <figure class="experiment" aria-labelledby="listeners">
      <div class="experiment-bar">
        {choices.map(topics => (
          <button type="button" key={topics.join()} aria-pressed={sent === topics ? 'true' : 'false'}
            set:onclick={() => this.next(() => sent = topics)}>{topics.length === 1 ? topics[0] : 'Both'}</button>
        ))}
      </div>
      <code class="emit">action.emit({JSON.stringify(sent.length === 1 ? sent[0] : sent)})</code>
      <table class="watchers">
        <thead>
          <tr><th scope="col">Tab</th><th scope="col">Tracks</th><th scope="col">Loader</th></tr>
        </thead>
        <tbody>
          {tabs.map(({ page, topic }) => (
            <tr key={page} data-active={sent.includes(topic)}>
              <th scope="row">{page}</th>
              <td><code>{topic}</code></td>
              <td>{sent.includes(topic) ? 'Runs' : 'Idle'}</td>
            </tr>
          ))}
        </tbody>
      </table>
      <output class="sample-result">
        {sent.length === 2
          ? 'Two loaders run. Note 7 is watching a different topic.'
          : `Only the “${tabs.find(tab => tab.topic === sent[0])!.page}” tab runs its loader. Topic names must match exactly.`}
      </output>
    </figure>
  )
}

export default Topics
