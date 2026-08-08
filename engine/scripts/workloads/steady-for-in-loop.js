if (typeof print !== "function") {
	globalThis.print = function(value) {
		console.log(String(value));
	};
}
function run(n) {
	var o = { a: 1, b: 2, c: 3, d: 4, e: 5 };
	var s = 0;
	for (var i = 0; i < n; i = i + 1) {
		for (var k in o) {
			s = s + o[k];
		}
	}
	return s;
}
print(run(200000));
