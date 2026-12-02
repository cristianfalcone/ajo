// Ajo, written the documented way (README.md, LLMs.md): a stateful App generator,
// state changes through this.next, per-element set:onclick handlers, a stateless Row
// component with a keyed, memoized tr, and one selected reference in state (jsfb #800).
// It imports the working tree, so the bench measures the current source.
// jsfb notes: none of #772, #796, #800 or #801 apply.
import { render } from '../../index.js'
import { build } from '../data.js'

const Button = ({ id, onclick, children }) =>
	<div class="col-sm-6 smallpad">
		<button id={id} class="btn btn-primary btn-block" type="button" set:onclick={onclick}>{children}</button>
	</div>

const Row = ({ row, selected, select, remove }) =>
	<tr key={row.id} class={selected ? 'danger' : null} memo={[row.label, selected]}>
		<td class="col-md-1">{row.id}</td>
		<td class="col-md-4"><a set:onclick={() => select(row)}>{row.label}</a></td>
		<td class="col-md-1"><a set:onclick={() => remove(row)}><span class="glyphicon glyphicon-remove" aria-hidden="true" /></a></td>
		<td class="col-md-6" />
	</tr>

function* App() {

	let data = [], selected = null

	const run = () => this.next(() => (data = build(1000), selected = null))
	const runlots = () => this.next(() => (data = build(10000), selected = null))
	const add = () => this.next(() => data = data.concat(build(1000)))
	const update = () => this.next(() => { for (let i = 0; i < data.length; i += 10) data[i].label += ' !!!' })
	const clear = () => this.next(() => (data = [], selected = null))
	const swaprows = () => this.next(() => { if (data.length > 998) [data[1], data[998]] = [data[998], data[1]] })
	const select = row => this.next(() => selected = row)
	const remove = row => this.next(() => data.splice(data.indexOf(row), 1))

	while (true) yield <>
		<div class="jumbotron" memo>
			<div class="row">
				<div class="col-md-6"><h1>Ajo</h1></div>
				<div class="col-md-6">
					<div class="row">
						<Button id="run" onclick={run}>Create 1,000 rows</Button>
						<Button id="runlots" onclick={runlots}>Create 10,000 rows</Button>
						<Button id="add" onclick={add}>Append 1,000 rows</Button>
						<Button id="update" onclick={update}>Update every 10th row</Button>
						<Button id="clear" onclick={clear}>Clear</Button>
						<Button id="swaprows" onclick={swaprows}>Swap Rows</Button>
					</div>
				</div>
			</div>
		</div>
		<table class="table table-hover table-striped test-data">
			<tbody>
				{data.map(row => <Row row={row} selected={row == selected} select={select} remove={remove} />)}
			</tbody>
		</table>
		<span class="preloadicon glyphicon glyphicon-remove" aria-hidden="true" memo />
	</>
}

App.attrs = { class: 'container' }

render(<App />, document.getElementById('main'))
