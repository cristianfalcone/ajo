if (typeof print !== "function") {
	globalThis.print = function(value) {
		console.log(String(value));
	};
}
var proto = {};
function run(n) {
	var o = Object.create(proto);
	o.a = 1;
	o.b = 2;
	o.c = 3;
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
