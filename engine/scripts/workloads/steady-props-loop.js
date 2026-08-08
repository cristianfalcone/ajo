if (typeof print !== "function") {
	globalThis.print = function(value) {
		console.log(String(value));
	};
}
function run(n) {
	var o = { a: 1, b: 2, c: 3 };
	var s = 0;
	for (var i = 0; i < n; i = i + 1) {
		o.a = o.a + 1;
		o.b = o.b + o.a;
		o.c = o.c + (i % 5);
		s = s + o.a + o.b + o.c;
	}
	return s;
}
print(run(250000));
