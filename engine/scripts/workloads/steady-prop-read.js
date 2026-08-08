if (typeof print !== "function") {
	globalThis.print = function(value) {
		console.log(String(value));
	};
}
function run(n) {
	var obj = { a: 1, b: 2, c: 3, d: 4 };
	var s = 0;
	for (var i = 0; i < n; i = i + 1) {
		s = s + obj.a;
		s = s + obj.b;
		s = s + obj.c;
		s = s + obj.d;
	}
	return s;
}
print(run(1000000));
