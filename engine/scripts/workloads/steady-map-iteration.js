if (typeof print !== "function") {
	globalThis.print = function(value) {
		console.log(String(value));
	};
}

function buildMap() {
	var map = new Map();
	for (var i = 0; i < 128; i = i + 1) {
		map.set(i, i * 2 + 1);
	}
	return map;
}

function run(n) {
	var map = buildMap();
	var total = 0;

	for (var i = 0; i < n; i = i + 1) {
		for (var entry of map.entries()) {
			total = total + entry[0] + entry[1];
		}
		for (var key of map.keys()) {
			total = total + key;
		}
		for (var value of map.values()) {
			total = total + value;
		}
	}

	return total + map.size;
}

print(run(1200));
