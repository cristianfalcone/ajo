if (typeof print !== "function") {
	globalThis.print = function(value) {
		console.log(String(value));
	};
}

function run(n) {
	var source = [1, 2, 3, 4, 5, 6];
	var total = 0;
	for (var i = 0; i < n; i = i + 1) {
		var [a, b, c] = source;
		var [, , d, e, f] = source;
		total = total + a + b + c + d + e + f;
	}
	return total;
}

print(run(400000));
