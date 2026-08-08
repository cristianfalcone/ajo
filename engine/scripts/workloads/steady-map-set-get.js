if (typeof print !== "function") {
	globalThis.print = function(value) {
		console.log(String(value));
	};
}

function run(n) {
	var map = new Map();
	for (var i = 0; i < 256; i = i + 1) {
		map.set(i, i * 3 + 1);
	}

	var total = 0;
	for (var i = 0; i < n; i = i + 1) {
		var key = i & 255;
		var value = (i * 13) & 2047;
		map.set(key, value);
		total = total + map.get(key);
		total = total + map.get((key + 17) & 255);
	}

	return total + map.size;
}

print(run(160000));
