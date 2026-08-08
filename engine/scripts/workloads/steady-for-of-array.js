if (typeof print !== "function") {
	globalThis.print = function(value) {
		console.log(String(value));
	};
}

function run(n) {
	var data = [1, 2, 3, 4, 5, 6, 7, 8];
	var total = 0;
	for (var i = 0; i < n; i = i + 1) {
		for (var value of data) {
			total = total + value;
		}
	}
	return total;
}

print(run(5000));
