if (typeof print !== "function") {
	globalThis.print = function(value) {
		console.log(String(value));
	};
}
function makeCounter(step) {
	var x = 0;
	return function(n) {
		var s = 0;
		for (var i = 0; i < n; i = i + 1) {
			x = x + step;
			s = s + x;
		}
		return s;
	};
}
var counter = makeCounter(3);
print(counter(350000));
