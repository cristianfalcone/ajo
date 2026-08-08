if (typeof print !== "function") {
	globalThis.print = function(value) {
		console.log(String(value));
	};
}

class Counter {
	constructor(seed) {
		this.seed = seed;
	}

	step(value) {
		return value + this.seed;
	}
}

function run(n) {
	var instance = new Counter(7);
	var total = 0;
	for (var i = 0; i < n; i = i + 1) {
		total = total + instance.step(i & 15);
	}
	return total;
}

print(run(100000));
