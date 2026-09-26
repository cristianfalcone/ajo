/** @jsx createElement */
// Port of js-framework-benchmark frameworks/keyed/crank/src/main.jsx
// (https://github.com/krausest/js-framework-benchmark), Apache-2.0.
// Changes: data comes from ../data.js; @b9g/crank 0.7 instead of 0.6 (same API here).
// jsfb notes: the Jumbotron delegates button clicks through one listener (#801).
import { Copy, createElement } from '@b9g/crank'
import { renderer } from '@b9g/crank/dom'
import { build } from '../data.js'

function Button({ id, title }) {
	return <div class="col-sm-6 smallpad">
		<button type="button" class="btn btn-primary btn-block" id={id}>{title}</button>
	</div>
}

function Jumbotron() {
	this.addEventListener('click', ev => {
		if (ev.target.tagName === 'BUTTON') {
			switch (ev.target.id) {
				case 'run':
					this.dispatchEvent(new CustomEvent('jsfb_set', { bubbles: true, detail: { amount: 1000 } }))
					break
				case 'runlots':
					this.dispatchEvent(new CustomEvent('jsfb_set', { bubbles: true, detail: { amount: 10000 } }))
					break
				case 'add':
					this.dispatchEvent(new CustomEvent('jsfb_add', { bubbles: true, detail: { amount: 1000 } }))
					break
				case 'update':
					this.dispatchEvent(new Event('jsfb_update', { bubbles: true }))
					break
				case 'clear':
					this.dispatchEvent(new Event('jsfb_clear', { bubbles: true }))
					break
				case 'swaprows':
					this.dispatchEvent(new Event('jsfb_swap', { bubbles: true }))
					break
			}
		}
	})

	return <div class="jumbotron">
		<div class="row">
			<div class="col-md-6"><h1>Crank</h1></div>
			<div class="col-md-6">
				<div class="row">
					<Button id="run" title="Create 1,000 rows" />
					<Button id="runlots" title="Create 10,000 rows" />
					<Button id="add" title="Append 1,000 rows" />
					<Button id="update" title="Update every 10th row" />
					<Button id="clear" title="Clear" />
					<Button id="swaprows" title="Swap Rows" />
				</div>
			</div>
		</div>
	</div>
}

function* Row({ selected, item }) {
	const onselect = () => this.dispatchEvent(new CustomEvent('jsfb_select', { bubbles: true, detail: { id: item.id } }))
	const ondelete = () => this.dispatchEvent(new CustomEvent('jsfb_remove', { bubbles: true, detail: { id: item.id } }))

	let oldSelected, oldLabel
	for ({ selected, item } of this) {
		if (oldSelected !== selected || oldLabel !== item.label) {
			oldSelected = selected
			oldLabel = item.label
			yield <tr class={selected ? 'danger' : null}>
				<td class="col-md-1">{item.id}</td>
				<td class="col-md-4"><a onclick={onselect}>{item.label}</a></td>
				<td class="col-md-1"><a onclick={ondelete}><span class="glyphicon glyphicon-remove" aria-hidden="true" /></a></td>
				<td class="col-md-6" />
			</tr>
		} else {
			yield <Copy />
		}
	}
}

function* Main() {
	let data = []
	let selected

	this.addEventListener('jsfb_set', ev => {
		data = build(ev.detail.amount)
		this.refresh()
	})
	this.addEventListener('jsfb_add', ev => {
		data = data.concat(build(ev.detail.amount))
		this.refresh()
	})
	this.addEventListener('jsfb_update', () => {
		for (let i = 0; i < data.length; i += 10) data[i].label += ' !!!'
		this.refresh()
	})
	this.addEventListener('jsfb_clear', () => {
		data = []
		this.refresh()
	})
	this.addEventListener('jsfb_swap', () => {
		if (data.length > 998) {
			[data[1], data[998]] = [data[998], data[1]]
			this.refresh()
		}
	})
	this.addEventListener('jsfb_remove', ev => {
		data.splice(data.findIndex(item => item.id === ev.detail.id), 1)
		this.refresh()
	})
	this.addEventListener('jsfb_select', ev => {
		selected = ev.detail.id
		this.refresh()
	})

	for ({} of this) {
		yield <div class="container">
			<Jumbotron />
			<table class="table table-hover table-striped test-data">
				<tbody>
					{data.map(item => <Row key={item.id} item={item} selected={item.id === selected} />)}
				</tbody>
			</table>
			<span class="preloadicon glyphicon glyphicon-remove" aria-hidden="true" />
		</div>
	}
}

renderer.render(<Main />, document.getElementById('main'))
