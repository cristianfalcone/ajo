if (typeof print !== "function") {
	globalThis.print = function(value) {
		console.log(String(value));
	};
}
function run(n) {
	var obj = { a: 1, b: 2, c: 3, d: 4 };
	for (var i = 0; i < n; i = i + 1) {
		obj.a = i;
		obj.b = i + 1;
		obj.c = i + 2;
		obj.d = i + 3;
	}
	return obj.a + obj.b + obj.c + obj.d;
}
print(run(1000000));
