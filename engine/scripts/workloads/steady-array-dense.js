if (typeof print !== "function") {
	globalThis.print = function(value) {
		console.log(String(value));
	};
}
function run(n) {
	var a = [0, 0, 0, 0, 0];
	var s = 0;
	for (var i = 0; i < n; i = i + 1) {
		a[i % 5] = a[i % 5] + 1;
		s = s + a[0] + a[1] + a[2] + a[3] + a[4];
	}
	return s;
}
print(run(500000));
