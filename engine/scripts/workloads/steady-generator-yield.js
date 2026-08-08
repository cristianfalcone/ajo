if (typeof print !== "function") {
	globalThis.print = function(value) {
		console.log(String(value));
	};
}

function* counter(limit) {
	var i = 0;
	while (i < limit) {
		yield i;
		i = i + 1;
	}
}

var total = 0;
for (var outer = 0; outer < 1000; outer = outer + 1) {
	var it = counter(500);
	for (;;) {
		var step = it.next();
		if (step.done)
			break;
		total = total + step.value;
	}
}

print(total);
