export function values() {
	function* generate() {
		yield 3
		yield 4
	}

	return [...generate()]
}
