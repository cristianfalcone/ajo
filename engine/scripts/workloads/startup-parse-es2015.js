if (typeof print !== "function") {
	globalThis.print = function(value) {
		console.log(String(value));
	};
}

const tag = Symbol("tag");

class Builder {
	constructor(seed) {
		this.seed = seed;
	}

	build(input) {
		let [a, b, ...rest] = input;
		const box = {
			[tag]: a + b + rest.length,
			text: `${a}:${b}:${rest.length}`
		};
		let total = this.seed;
		for (const value of rest) {
			total += value;
		}
		return total + box[tag] + box.text.length;
	}
}

const builder = new Builder(4);
print(builder.build([1, 2, 3, 4, 5]));
