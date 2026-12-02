// Port of js-framework-benchmark frameworks/keyed/solid/src/main.jsx
// (https://github.com/krausest/js-framework-benchmark), Apache-2.0.
// Changes: data comes from ../data.js, which creates each row with its label signal directly, as jsfb does.
// Compiled with babel-preset-solid like jsfb (For is a built-in the compiler imports).
// jsfb notes: none of #772, #796, #800 or #801 apply.
import { batch, createSelector, createSignal } from 'solid-js'
import { render } from 'solid-js/web'
import { build } from '../data.js'

const buildData = count => build(count, (id, value) => {
	const [label, setLabel] = createSignal(value)
	return { id, label, setLabel }
})

const Button = ([id, text, fn]) =>
	<div class="col-sm-6 smallpad">
		<button prop:id={id} class="btn btn-primary btn-block" type="button" onClick={fn}>{text}</button>
	</div>

render(() => {
	const [data, setData] = createSignal([])
	const [selected, setSelected] = createSignal(null)
	const run = () => setData(buildData(1_000))
	const runLots = () => setData(buildData(10_000))
	const add = () => setData(d => [...d, ...buildData(1_000)])
	const update = () => batch(() => {
		for (let i = 0, d = data(), len = d.length; i < len; i += 10) d[i].setLabel(l => l + ' !!!')
	})
	const clear = () => setData([])
	const swapRows = () => {
		const list = data().slice()
		if (list.length > 998) {
			const item = list[1]
			list[1] = list[998]
			list[998] = item
			setData(list)
		}
	}
	const isSelected = createSelector(selected)

	return <div class="container">
		<div class="jumbotron">
			<div class="row">
				<div class="col-md-6"><h1>Solid</h1></div>
				<div class="col-md-6">
					<div class="row">
						<Button {...['run', 'Create 1,000 rows', run]} />
						<Button {...['runlots', 'Create 10,000 rows', runLots]} />
						<Button {...['add', 'Append 1,000 rows', add]} />
						<Button {...['update', 'Update every 10th row', update]} />
						<Button {...['clear', 'Clear', clear]} />
						<Button {...['swaprows', 'Swap Rows', swapRows]} />
					</div>
				</div>
			</div>
		</div>
		<table class="table table-hover table-striped test-data">
			<tbody>
				<For each={data()}>
					{row => {
						const rowId = row.id
						return <tr class={isSelected(rowId) ? 'danger' : ''}>
							<td class="col-md-1" textContent={rowId} />
							<td class="col-md-4"><a onClick={() => setSelected(rowId)} textContent={row.label()} /></td>
							<td class="col-md-1">
								<a onClick={() => setData(d => d.toSpliced(d.findIndex(d => d.id === rowId), 1))}>
									<span class="glyphicon glyphicon-remove" aria-hidden="true" />
								</a>
							</td>
							<td class="col-md-6" />
						</tr>
					}}
				</For>
			</tbody>
		</table>
		<span class="preloadicon glyphicon glyphicon-remove" aria-hidden="true" />
	</div>
}, document.getElementById('main'))
