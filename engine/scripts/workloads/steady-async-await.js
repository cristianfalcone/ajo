if (typeof print !== "function") {
	globalThis.print = function(value) {
		console.log(String(value));
	};
}

async function accumulate(limit) {
	var total = 0;
	for (var outer = 0; outer < limit; outer = outer + 1) {
		for (var inner = 0; inner < 500; inner = inner + 1) {
			total = total + await inner;
		}
	}
	return total;
}

accumulate(200).then(function(total) {
	print(total);
});
