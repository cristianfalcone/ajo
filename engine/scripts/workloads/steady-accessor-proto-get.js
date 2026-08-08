if (typeof print !== "function") {
	globalThis.print = function(value) {
		console.log(String(value));
	};
}
function getter() {
	return 42;
}
var proto = {};
Object.defineProperty(proto, "x", { get: getter });
var obj = Object.create(proto);
function run(n) {
	var s = 0;
	for (var i = 0; i < n; i = i + 1) {
		s = s + obj.x;
	}
	return s;
}
print(run(600000));
