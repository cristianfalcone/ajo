if (typeof print !== "function") {
	globalThis.print = function(value) {
		console.log(String(value));
	};
}

var values = [];
for (var i = 0; i < 128; i = i + 1) {
	values[i] = (i % 17) === 0 ? null : (i * 3 - 7);
}

function run(n) {
	var total = 0;
	for (var i = 0; i < n; i = i + 1) {
		values[0] = i;
		values[1] = i + 1;
		var text = JSON.stringify(values);
		total = total + text.length + text.charCodeAt(1);
	}
	return total;
}

print(run(30000));
