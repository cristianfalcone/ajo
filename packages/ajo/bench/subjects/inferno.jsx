// Port of js-framework-benchmark frameworks/keyed/inferno/src/{controller.jsx,store.es6.js}
// (https://github.com/krausest/js-framework-benchmark), Apache-2.0.
// Changes: data comes from ../data.js and the store is inlined. Compiled with
// babel-plugin-inferno like jsfb, so $HasTextChildren and $HasKeyedChildren apply.
// jsfb notes: none of #772, #796, #800 or #801 apply.
import { linkEvent, Component, render } from 'inferno'
import { build } from '../data.js'

class Store {
	constructor() {
		this.data = []
		this.selected = undefined
	}
	updateData() {
		const data = this.data
		for (let i = 0; i < data.length; i += 10) {
			const item = data[i]
			data[i] = { id: item.id, label: item.label + ' !!!' }
		}
	}
	delete(id) {
		const data = this.data
		data.splice(data.findIndex(d => d.id === id), 1)
	}
	run() {
		this.data = []
		this.add()
		this.selected = undefined
	}
	add() {
		for (const row of build(1000)) this.data.push(row)
	}
	update() {
		this.updateData()
	}
	select(id) {
		this.selected = id
	}
	runLots() {
		this.data = build(10000)
		this.selected = undefined
	}
	clear() {
		this.data = []
		this.selected = undefined
	}
	swapRows() {
		const data = this.data
		if (data.length > 998) {
			const a = data[1]
			data[1] = data[998]
			data[998] = a
		}
	}
}

function Row({ label, id, selected, deleteFunc, selectFunc }) {
	return <tr className={selected ? 'danger' : null}>
		<td className="col-md-1" $HasTextChildren>{id}</td>
		<td className="col-md-4"><a onClick={linkEvent(id, selectFunc)} $HasTextChildren>{label}</a></td>
		<td className="col-md-1"><a onClick={linkEvent(id, deleteFunc)}><span className="glyphicon glyphicon-remove" aria-hidden="true" /></a></td>
		<td className="col-md-6" />
	</tr>
}

Row.defaultHooks = {
	onComponentShouldUpdate(lastProps, nextProps) {
		return nextProps.label !== lastProps.label || nextProps.selected !== lastProps.selected
	},
}

function createRows(store, deleteFunc, selectFunc) {
	const rows = [], data = store.data, selected = store.selected

	for (let i = 0; i < data.length; i++) {
		const d = data[i], id = d.id
		rows.push(<Row selected={id === selected} key={id} label={d.label} id={id} deleteFunc={deleteFunc} selectFunc={selectFunc} />)
	}

	return rows
}

function Header({ run, runLots, add, update, clear, swapRows }) {
	return <div className="jumbotron">
		<div className="row">
			<div className="col-md-6"><h1>Inferno</h1></div>
			<div className="col-md-6">
				<div className="row">
					<div className="col-sm-6 smallpad"><button type="button" className="btn btn-primary btn-block" id="run" onClick={run}>Create 1,000 rows</button></div>
					<div className="col-sm-6 smallpad"><button type="button" className="btn btn-primary btn-block" id="runlots" onClick={runLots}>Create 10,000 rows</button></div>
					<div className="col-sm-6 smallpad"><button type="button" className="btn btn-primary btn-block" id="add" onClick={add}>Append 1,000 rows</button></div>
					<div className="col-sm-6 smallpad"><button type="button" className="btn btn-primary btn-block" id="update" onClick={update}>Update every 10th row</button></div>
					<div className="col-sm-6 smallpad"><button type="button" className="btn btn-primary btn-block" id="clear" onClick={clear}>Clear</button></div>
					<div className="col-sm-6 smallpad"><button type="button" className="btn btn-primary btn-block" id="swaprows" onClick={swapRows}>Swap Rows</button></div>
				</div>
			</div>
		</div>
	</div>
}

Header.defaultHooks = {
	onComponentShouldUpdate() {
		return false
	},
}

class Controller extends Component {
	constructor(props, context) {
		super(props, context)
		this.state = { store: new Store() }
		for (const name of ['select', 'delete', 'add', 'run', 'update', 'runLots', 'clear', 'swapRows']) this[name] = this[name].bind(this)
	}
	run(event) {
		event.stopPropagation()
		this.state.store.run()
		this.setState({ store: this.state.store })
	}
	add(event) {
		event.stopPropagation()
		this.state.store.add()
		this.setState({ store: this.state.store })
	}
	update(event) {
		event.stopPropagation()
		this.state.store.update()
		this.setState({ store: this.state.store })
	}
	select(id, event) {
		event.stopPropagation()
		this.state.store.select(id)
		this.setState({ store: this.state.store })
	}
	delete(id, event) {
		event.stopPropagation()
		this.state.store.delete(id)
		this.setState({ store: this.state.store })
	}
	runLots(event) {
		event.stopPropagation()
		this.state.store.runLots()
		this.setState({ store: this.state.store })
	}
	clear(event) {
		event.stopPropagation()
		this.state.store.clear()
		this.setState({ store: this.state.store })
	}
	swapRows(event) {
		event.stopPropagation()
		this.state.store.swapRows()
		this.setState({ store: this.state.store })
	}
	render() {
		return <div className="container">
			<Header run={this.run} runLots={this.runLots} add={this.add} update={this.update} clear={this.clear} swapRows={this.swapRows} />
			<table className="table table-hover table-striped test-data">
				<tbody $HasKeyedChildren>{createRows(this.state.store, this.delete, this.select)}</tbody>
			</table>
			<span className="preloadicon glyphicon glyphicon-remove" aria-hidden="true" />
		</div>
	}
}

render(<Controller />, document.getElementById('main'))
