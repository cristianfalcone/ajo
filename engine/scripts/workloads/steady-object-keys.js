if (typeof print !== "function") {
	globalThis.print = function(value) {
		console.log(String(value));
	};
}
function run(n) {
	var obj = { a: 1, b: 2, c: 3, d: 4 };
	var s = 0;
	for (var i = 0; i < n; i = i + 1) {
		s = s + Object.keys(obj).length;
	}
	return s;
}
print(run(250000));
