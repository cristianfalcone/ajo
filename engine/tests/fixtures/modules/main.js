import { values } from './lib.js'

const numbers = await Promise.resolve().then(values).then(value => value)
const totals = new Map([['sum', BigInt(numbers[0] + numbers[1])]])

console.log(/ajo/.test('ajo'), JSON.stringify({ ready: true }))
console.log(totals.get('sum').toString())
