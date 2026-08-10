export function sourceProbe() {
	return 'source probe'
}

export function middleFrame() {
	deepestFrame()
}

function deepestFrame() {
	throw new Error('stripped stack boom')
}
