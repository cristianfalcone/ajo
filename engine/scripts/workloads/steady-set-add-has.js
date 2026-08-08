if (typeof print !== "function") {
	globalThis.print = function(value) {
		console.log(String(value));
	};
}

function seedSet(set, base) {
	for (var i = 0; i < 128; i = i + 1) {
		set.add((base + i * 3) & 255);
	}
}

function run(n) {
	var set = new Set();
	var total = 0;
	seedSet(set, 0);

	for (var batch = 0; batch < n; batch = batch + 1) {
		set.clear();
		seedSet(set, batch & 255);

		for (var i = 0; i < 64; i = i + 1) {
			var key = (batch + i * 5) & 255;
			set.add(key);
			if (set.has(key)) {
				total = total + key;
			}
			if (set.has((key + 11) & 255)) {
				total = total + 1;
			}
		}

		total = total + set.size;
	}

	return total;
}

print(run(2000));
