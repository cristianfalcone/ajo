import { middleFrame, sourceProbe } from './deep.js'

console.log(sourceProbe.toString())
Promise.resolve().then(function scheduledFrame() {
	middleFrame()
})
