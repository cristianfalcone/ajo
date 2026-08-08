if (typeof print !== "function") {
	globalThis.print = function(value) {
		console.log(String(value));
	};
}
function run(n) {
	var s = 0;
	for (var i = 0; i < n; i = i + 1) {
		try {
			if (i % 10 === 0) throw i;
			s = s + i;
		} catch (e) {
			s = s + e + 1;
		}
	}
	return s;
}
print(run(500000));
