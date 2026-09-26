// Port of js-framework-benchmark frameworks/keyed/preact-hooks/src/main.jsx
// (https://github.com/krausest/js-framework-benchmark), Apache-2.0.
// Changes: data comes from ../data.js; the debug console.log in run is dropped
// (the harness listens to the console).
// jsfb notes: none of #772, #796, #800 or #801 apply.
import { h, render } from 'preact'
import { useState } from 'preact/hooks'
import { build } from '../data.js'

const Button = ({ id, text, fn }) =>
	<div class="col-sm-6 smallpad">
		<button id={id} class="btn btn-primary btn-block" type="button" onClick={fn}>{text}</button>
	</div>

const App = () => {
	const [data, setData] = useState([])
	const [selected, setSelected] = useState(null)

	const run = () => setData(build(1000))
	const runLots = () => setData(build(10000))
	const add = () => setData(prev => [...prev, ...build(1000)])
	const update = () => {
		const next = data.slice(0)
		for (let i = 0, len = data.length; i < len; i += 10) next[i] = { id: data[i].id, label: data[i].label + ' !!!' }
		setData(next)
	}
	const swapRows = () => {
		const d = data.slice()
		if (d.length > 998) {
			const tmp = d[1]
			d[1] = d[998]
			d[998] = tmp
			setData(d)
		}
	}
	const clear = () => setData([])
	const remove = id => setData(prev => prev.filter(d => d.id !== id))

	return <div class="container">
		<div class="jumbotron">
			<div class="row">
				<div class="col-md-6"><h1>Preact Hooks</h1></div>
				<div class="col-md-6">
					<div class="row">
						<Button id="run" text="Create 1,000 rows" fn={run} />
						<Button id="runlots" text="Create 10,000 rows" fn={runLots} />
						<Button id="add" text="Append 1,000 rows" fn={add} />
						<Button id="update" text="Update every 10th row" fn={update} />
						<Button id="clear" text="Clear" fn={clear} />
						<Button id="swaprows" text="Swap Rows" fn={swapRows} />
					</div>
				</div>
			</div>
		</div>
		<table class="table table-hover table-striped test-data">
			<tbody>
				{data.map(row => {
					const rowId = row.id
					return <tr key={rowId} class={selected === rowId ? 'danger' : ''}>
						<td class="col-md-1">{rowId}</td>
						<td class="col-md-4"><a onClick={() => setSelected(rowId)}>{row.label}</a></td>
						<td class="col-md-1"><a onClick={() => remove(rowId)}><span class="glyphicon glyphicon-remove" aria-hidden="true" /></a></td>
						<td class="col-md-6" />
					</tr>
				})}
			</tbody>
		</table>
		<span class="preloadicon glyphicon glyphicon-remove" aria-hidden="true" />
	</div>
}

render(<App />, document.getElementById('main'))
