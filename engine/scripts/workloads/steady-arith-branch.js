if (typeof print !== "function") {
	globalThis.print = function(value) {
		console.log(String(value));
	};
}
function run(n) {
	var s = 0;
	for (var i = 0; i < n; i = i + 1) {
		if ((i % 2) === 0) {
			s = s + i;
		} else {
			s = s - i;
		}
		s = s + (i % 7);
	}
	return s;
}
print(run(1200000));
