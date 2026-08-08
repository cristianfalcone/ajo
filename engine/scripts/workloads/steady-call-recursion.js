if (typeof print !== "function") {
	globalThis.print = function(value) {
		console.log(String(value));
	};
}
function fib(n) {
	if (n < 2) return n;
	return fib(n - 1) + fib(n - 2);
}
function run(n) {
	var s = 0;
	for (var i = 0; i < n; i = i + 1) {
		s = s + fib(18);
	}
	return s;
}
print(run(80));
