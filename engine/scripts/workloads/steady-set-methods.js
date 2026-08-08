if (typeof print !== "function") {
	globalThis.print = function(value) {
		console.log(String(value));
	};
}

function buildRangeSet(start, count) {
	var set = new Set();
	for (var i = 0; i < count; i = i + 1) {
		set.add(start + i);
	}
	return set;
}

function run(n) {
	var a = buildRangeSet(0, 64);
	var b = buildRangeSet(32, 64);
	var c = buildRangeSet(96, 64);
	var d = buildRangeSet(192, 32);
	var total = 0;

	for (var i = 0; i < n; i = i + 1) {
		var union = a.union(b);
		var intersection = a.intersection(b);
		var difference = b.difference(a);
		var symmetric = a.symmetricDifference(c);

		total = total + union.size;
		total = total + intersection.size;
		total = total + difference.size;
		total = total + symmetric.size;

		if (a.isSubsetOf(union)) {
			total = total + 1;
		}
		if (union.isSupersetOf(b)) {
			total = total + 1;
		}
		if (a.isDisjointFrom(d)) {
			total = total + 1;
		}
	}

	return total;
}

print(run(1500));
